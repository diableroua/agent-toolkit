#!/usr/bin/env perl

# Gathers the material of a review into two folders outside the repository:
# one for the code reviewer, without a word of the author, and one for the
# request checker. Prints what the main session needs, the prompts included.
#
#   collect.pl [--session ID] [--out DIR] [--spec FILE]... [TARGET]
#   collect.pl [--out DIR] --fixes REVIEW_DIR
#
# TARGET: nothing (current branch), "uncommitted", A..B, a branch or commit,
# a pull request number or URL.
#
# --spec names a spec or a plan that the change was made for. Those with a usual
# name are found without it.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use File::Path ();
use File::Spec ();
use File::Temp ();
use POSIX ();
use ChangeReview::Copy ();
use ChangeReview::Project ();
use ChangeReview::Git qw(git git_ok lines default_branch native slashes shown_name worktree_tree);
use ChangeReview::Transcripts ();

umask 077;
binmode STDOUT;

# Up to here a diff fits on one screen or two and its mistakes are local.
my ($SMALL_LINES, $SMALL_FILES) = (60, 3);
my ($LARGE_LINES, $LARGE_FILES) = (400, 25);
my $COPY_FILES = 20_000;
my $GENERATED = qr{(?:^|/)(?:package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?
	|Cargo\.lock|poetry\.lock|uv\.lock|Pipfile\.lock|Gemfile\.lock|composer\.lock|go\.sum|flake\.lock)\z
	|\.min\.(?:js|css)\z|\.(?:js|css)\.map\z}x;

# Documents that say what is wanted. Many projects keep one plan per task: then
# only those that belong to the change are named.
my $DOCUMENT = qr{\.(?:md|mdx|rst|adoc)\z}i;
my $SPEC = qr{(?:^|/)(?:\.?(?:specs|plans)/|(?:[^/]*[-_. ])?(?:specs?|specification|requirements|prd|plans?)[-_. ][^/]*\z)}i;
my $MANY_SPECS = 5;

my %opt = (spec => []);
my @rest;
while (@ARGV) {
	my $arg = shift @ARGV;
	if ($arg eq '--spec') { push @{ $opt{spec} }, shift @ARGV // '' }
	elsif ($arg =~ /^--(session|out|fixes)\z/) { $opt{$1} = shift @ARGV }
	elsif ($arg =~ /^--/) { fail("unknown option $arg") }
	else { push @rest, $arg }
}
fail('give one target, not several: ' . join ' ', @rest) if @rest > 1;
my $target = $rest[0] // '';

my ($repo) = lines(git('.', 'rev-parse', '--show-toplevel'));
fail('this is not a git working directory') if !defined $repo;
my $default = default_branch($repo);
my $head_now = commit('HEAD');
my @notes;

my $change = $opt{fixes} ? fixes($opt{fixes}) : resolve($target);
my $files = changed_files($change);
fail("nothing to review: $change->{name} has no changes") if !@$files;

my $tmp = make_room();
my $review = folder('code');
$change->{root} = code_root($change);
# Wrong versions are tried apart, where no other agent is reading.
my $only_words = !grep { $_->{path} !~ /\.(?:md|mdx|txt|rst|adoc)\z/i } @$files;
$change->{trial} = code_root($change) if !$opt{fixes} && $change->{root} ne $repo && !$only_words;
give_dependencies();
my $size = size_of($files);
my $shown = write_diff("$review/diff.patch", $change, $files);
write_history("$review/history.md", $change, $files);
write_change("$review/change.md", $change, $files, $shown, $size);
write_state($review, $change);

if ($opt{fixes}) {
	print "Fixes since the review: $size->{lines} changed lines in $size->{files} file(s)\n";
	print_notes();
	print "\nMaterial: $review\n";
	exit 0;
}

my $request = folder('request');
for my $name ('change.md', 'diff.patch') {
	spew("$request/$name", slurp("$review/$name"));
}
my @specs;
my $found = write_request("$request/request.md", $change);
print_summary();
exit 0;

sub fail { print STDERR "change-review: $_[0]\n"; exit 1 }

sub commit {
	my ($name) = @_;
	return undef if !defined $name || $name =~ /^-/;
	my ($hash) = lines(git($repo, 'rev-parse', '--verify', '--quiet', "$name^{commit}"));
	return $hash;
}

sub tree_of { return (lines(git($repo, 'rev-parse', "$_[0]^{tree}")))[0] }

sub commit_time { return (lines(git($repo, 'log', '-1', '--no-show-signature', '--format=%ct', $_[0])))[0] // 0 }

sub resolve {
	my ($want) = @_;
	return uncommitted() if $want eq 'uncommitted';
	return pull_request($want) if $want =~ m{^(?:#|pr/)?\d+\z} && !commit("refs/heads/$want") || $want =~ m{^https?://.*/pull/\d+};
	fail('this repository has no commits yet; use the target "uncommitted"') if !defined $head_now;

	if ($want =~ /^(.*?)\.\.(\.?)(.*)\z/) {
		my ($from, $to) = (commit($1 eq '' ? 'HEAD' : $1), commit($3 eq '' ? 'HEAD' : $3));
		fail("cannot find both ends of $want") if !$from || !$to;
		($from) = lines(git($repo, 'merge-base', $from, $to)) if $2;
		fail("$want has no common commit") if !$from;
		return { name => "range $want", base => $from, head => $to, tree => tree_of($to) };
	}

	my $head = $want eq '' ? $head_now : commit($want) // commit("origin/$want");
	fail("cannot find a branch or commit named $want") if !$head;
	my $base = fork_point($head);
	if ($want eq '' && (!$base || $base eq $head)) {
		return uncommitted() if dirty();
		fail('nothing to review: this branch has no commits of its own and no uncommitted changes');
	}
	fail("cannot find where $want left the default branch; give a range A..B") if !$base;
	my ($branch) = lines(git($repo, 'symbolic-ref', '--short', 'HEAD'));
	my $name = $want ne '' ? $want : 'branch ' . ($branch // substr $head, 0, 10);
	push @notes, 'Uncommitted changes are not part of this review (target "uncommitted" reviews them).'
		if $head eq $head_now && dirty();
	return { name => $name, base => $base, head => $head, tree => tree_of($head) };
}

sub dirty { return length(git($repo, 'status', '--porcelain') // '') > 0 }

sub uncommitted {
	my $base = $head_now // empty_tree();
	my $tree = worktree_tree($repo) // fail('git could not read the uncommitted files');
	return { name => 'uncommitted changes', base => $base, head => $base, tree => $tree, uncommitted => 1 };
}

sub empty_tree { return (lines(git($repo, 'hash-object', '-t', 'tree', '/dev/null')))[0] }

# The default branch may be ahead locally or on the remote: the nearer fork
# point is the true one.
sub fork_point {
	my ($head) = @_;
	my ($best, $distance);
	for my $ref (grep { defined } commit("refs/heads/$default"), commit("refs/remotes/origin/$default")) {
		my ($base) = lines(git($repo, 'merge-base', $head, $ref)) or next;
		next if $base eq $head && $ref eq $head && commit("refs/remotes/origin/$default");
		my ($count) = lines(git($repo, 'rev-list', '--count', "$base..$head"));
		($best, $distance) = ($base, $count) if !defined $distance || $count < $distance;
	}
	return $best;
}

sub pull_request {
	my ($want) = @_;
	(my $id = $want) =~ s{^(?:#|pr/)}{};
	my $fields = 'number,title,body,url,baseRefName,headRefOid,closingIssuesReferences';
	my $pr = gh_json('pr', 'view', $id, '--json', $fields)
		// fail("gh could not read pull request $id: is GitHub CLI installed and signed in?");
	my ($owner) = $pr->{url} =~ m{^https?://[^/]+/(.+)/pull/\d+};
	my $remote = 'origin';
	for (lines(git($repo, 'remote', '-v'))) {
		$remote = $1 if /^(\S+)\s+\S*[:\/]\Q$owner\E(?:\.git)?\/?\s/i;
	}
	git_ok($repo, 'fetch', '--quiet', '--no-tags', $remote, "refs/pull/$pr->{number}/head")
		|| fail("cannot fetch pull request $pr->{number} from $remote");
	my $head = commit($pr->{headRefOid}) // fail('the head of the pull request was not fetched');
	git_ok($repo, 'fetch', '--quiet', '--no-tags', $remote, "refs/heads/$pr->{baseRefName}")
		|| fail("cannot fetch $pr->{baseRefName} from $remote");
	my ($base) = lines(git($repo, 'merge-base', $head, 'FETCH_HEAD'));
	fail('the pull request shares no commit with its base') if !$base;
	my @issues;
	for my $issue (@{ $pr->{closingIssuesReferences} || [] }) {
		my $seen = gh_json('issue', 'view', $issue->{url}, '--json', 'number,title,body');
		push @issues, $seen if $seen;
	}
	return {
		name => "pull request #$pr->{number}", base => $base, head => $head, tree => tree_of($head),
		pr => $pr, issues => \@issues,
	};
}

sub gh_json {
	require JSON::PP;
	open my $pipe, '-|', 'gh', @_ or return undef;
	local $/;
	my $out = <$pipe>;
	close $pipe;
	return $? == 0 ? eval { JSON::PP->new->utf8->decode($out) } : undef;
}

# What changed in the files since an earlier review, committed or not.
sub fixes {
	my ($dir) = @_;
	my %state = map { /^(\w+)\t(.*)/ ? ($1 => $2) : () } lines(slurp(slashes($dir) . '/state'));
	fail("$dir is not the folder of a review") if !$state{tree};
	fail('the reviewed commit is not in the current branch: check that branch out first')
		if $head_now && commit($state{head}) && !git_ok($repo, 'merge-base', '--is-ancestor', $state{head}, 'HEAD');
	my $now = worktree_tree($repo) // fail('git could not read the current files');
	return {
		name => 'fixes', base => $state{tree}, head => $head_now // $state{head}, tree => $now,
		reviewed_base => $state{base}, uncommitted => 1,
	};
}

sub changed_files {
	my ($change) = @_;
	my $out = git($repo, 'diff', '--numstat', '-z', '-M', '--no-ext-diff', '--no-textconv', $change->{base}, $change->{tree});
	fail('git could not compare the two states') if !defined $out;
	my %status;
	my @raw = split /\0/, git($repo, 'diff', '--name-status', '-z', '-M', '--no-ext-diff', $change->{base}, $change->{tree}) // '';
	while (@raw) {
		my $code = substr shift @raw, 0, 1;
		my $path = shift @raw;
		$path = shift @raw if $code eq 'R' || $code eq 'C';
		$status{$path} = $code;
	}
	my @files;
	my @parts = split /\0/, $out;
	while (@parts) {
		my ($added, $deleted, $path) = split /\t/, shift(@parts), 3;
		my $old = $path;
		($old, $path) = (shift @parts, shift @parts) if $path eq '';
		push @files, {
			path => $path, old => $old, status => $status{$path} // 'M',
			binary => $added eq '-', added => $added eq '-' ? 0 : $added, deleted => $deleted eq '-' ? 0 : $deleted,
			generated => scalar($path =~ $GENERATED),
		};
	}
	return \@files;
}

sub size_of {
	my ($files) = @_;
	my @own = grep { !$_->{generated} } @$files;
	my $lines = 0;
	$lines += $_->{added} + $_->{deleted} for @own;
	my $name = $lines <= $SMALL_LINES && @own <= $SMALL_FILES ? 'small'
		: $lines > $LARGE_LINES || @own > $LARGE_FILES ? 'large'
		: 'full';
	return { lines => $lines, files => scalar @$files, name => $name };
}

sub make_room {
	my $parent = slashes($opt{out} // File::Spec->tmpdir) . '/change-review';
	File::Path::make_path($parent);
	fail("cannot create $parent") if !-d $parent || !-w _;
	# Old material holds code and messages: do not let it pile up.
	my @old = grep { -M $_ > 2 } glob_dirs($parent);
	return $parent if !@old;
	# In the background: a copy with its dependencies takes a while.
	my $pid = fork;
	return $parent if $pid;
	if (defined $pid) {
		open STDIN, '<', File::Spec->devnull;
		open $_, '>', File::Spec->devnull for \*STDOUT, \*STDERR;
	}
	ChangeReview::Copy::remove($_) for @old;
	POSIX::_exit(0) if defined $pid;
	return $parent;
}

sub glob_dirs {
	my ($parent) = @_;
	opendir my $dir, $parent or return ();
	return grep { -d } map { "$parent/$_" } grep { /^(?:code|request|copy)-\w+\z/ } readdir $dir;
}

# Separate folders with random names: an agent that gets one cannot guess the other.
sub folder { return native(File::Temp::tempdir("$_[0]-XXXXXXXX", DIR => $tmp)) }

sub slurp {
	open my $in, '<:raw', $_[0] or return '';
	local $/;
	return <$in> // '';
}

sub spew {
	my ($file, $text) = @_;
	open my $out, '>:raw', $file or fail("cannot write $file: $!");
	print {$out} $text;
	close $out or fail("cannot write $file: $!");
}

# A copy of the reviewed files without the git history. The agents run code in
# it, so neither the project nor its history is within their reach by accident.
sub code_root {
	my ($change) = @_;
	my $count = () = lines(git($repo, 'ls-tree', '-r', '--name-only', $change->{tree}));
	if ($count > $COPY_FILES) {
		push @notes, 'The repository is too big to copy: the agents only read the files of the working directory, which may differ from the reviewed ones, and run nothing.';
		return $repo;
	}
	my $copy = folder('copy');
	local $ENV{GIT_INDEX_FILE} = "$copy.index";
	local $ENV{GIT_LFS_SKIP_SMUDGE} = 1;
	my $done = git_ok($repo, 'read-tree', $change->{tree})
		&& git_ok($repo, 'checkout-index', '--all', "--prefix=$copy/");
	unlink "$copy.index";
	fail('git could not write out the reviewed files') if !$done;
	ChangeReview::Copy::cut_links_out($copy);
	return $copy;
}

# Remembers the project as it is, then gives the copies dependencies of their own.
sub give_dependencies {
	my @folders = ChangeReview::Copy::folders($repo);
	my $before = $opt{fixes} ? slashes($opt{fixes}) : '';
	# Nothing was installed since the review: its copy still fits.
	my ($earlier) = $before ne '' ? slurp("$before/state") =~ /^copy\t(.+)/m : ();
	my $same = $earlier && -d $earlier && ChangeReview::Project::compare($repo, "$before.project");
	my $walk = ChangeReview::Copy::walk($repo, \@folders);
	ChangeReview::Project::save("$review.project", ChangeReview::Project::look($repo, \@folders, $walk));
	if (my @damaged = ChangeReview::Project::damaged_before($walk)) {
		push @notes, 'BEFORE this review ' . @damaged . " link(s) in the project's dependencies already led into a temporary copy, such as " . shown_name($damaged[0]) . ".\n"
			. ChangeReview::Project::repair($repo);
	}
	$change->{installed} = [];
	# Remembered in any case, as the check at the end looks at all of them, but documents need no copy.
	return if $only_words || !@folders || $change->{root} eq $repo;
	# What this copy has a place for. A review of documents only made a copy without any.
	my @needed = grep { (my $parent = "$change->{root}/$_") =~ s{/[^/]+\z}{}; -d $parent } @folders;
	if ($same && !%{ $same->{dependencies} } && !grep { !-d "$earlier/$_" } @needed) {
		ChangeReview::Copy::borrow_dependencies($earlier, $change->{root}, @folders);
	}
	elsif (my $why = ChangeReview::Copy::copy_dependencies($repo, $change->{root}, \@folders, $walk)) {
		push @notes, "The installed dependencies were not copied: $why. The agents run only what works without them.";
		return;
	}
	ChangeReview::Copy::borrow_dependencies($change->{root}, $change->{trial}, @folders) if $change->{trial};
	$change->{installed} = [grep { -d "$change->{root}/$_" } @folders];
}

sub write_diff {
	my ($file, $change, $files) = @_;
	my (%line, $text);
	$text = '';
	my $at = 1;
	for my $item (grep { !$_->{generated} } @$files) {
		my @paths = $item->{old} eq $item->{path} ? ($item->{path}) : ($item->{old}, $item->{path});
		my $part = git($repo, '--literal-pathspecs', 'diff', '--no-color', '--no-ext-diff', '--no-textconv', '-M',
			'--src-prefix=a/', '--dst-prefix=b/', $change->{base}, $change->{tree}, '--', @paths) // '';
		$line{ $item->{path} } = $at;
		$at += $part =~ tr/\n//;
		$text .= $part;
	}
	spew($file, $text);
	return \%line;
}

# Which commits last touched the lines this change replaces. Only commits
# before the change: its own messages are the author's explanation.
sub write_history {
	my ($file, $change, $files) = @_;
	my $text = "# History of the changed code, before this change\n\n";
	my $old = commit($change->{reviewed_base} // $change->{base});
	if (!$old || $change->{reviewed_base}) {
		spew($file, $text . "Not collected.\n");
		return;
	}
	my @known = grep { $_->{status} ne 'A' && !$_->{binary} && !$_->{generated} } @$files;
	if (@known > 30) {
		# Where most was replaced there is most to lose; deleted files last.
		@known = sort { ($a->{status} eq 'D') <=> ($b->{status} eq 'D') || $b->{deleted} <=> $a->{deleted} || $a->{path} cmp $b->{path} } @known;
		splice @known, 30;
		push @notes, 'History covers only the 30 changed files with the most replaced lines.';
		$text .= "Only the 30 changed files with the most replaced lines.\n\n";
	}
	for my $item (@known) {
		my $diff = git($repo, 'diff', '-U0', '--no-color', '--no-ext-diff', '--no-textconv', '-M', $change->{base}, $change->{tree},
			'--', $item->{old}, $item->{path}) // '';
		my @ranges;
		while ($diff =~ /^@@ -(\d+)(?:,(\d+))? /mg) {
			my ($start, $count) = ($1, $2 // 1);
			push @ranges, '-L', "$start,+$count" if $count > 0;
		}
		splice @ranges, 100 if @ranges > 100;
		my %touched;
		if (@ranges) {
			for (lines(git($repo, 'blame', '-l', '-s', @ranges, $old, '--', $item->{old}))) {
				$touched{$1}++ if /^\^?([0-9a-f]{39,64})/;
			}
		}
		$text .= '## ' . shown_name($item->{path}) . "\n\n";
		$text .= "Last commits to this file:\n"
			. (git($repo, 'log', '-5', '--no-show-signature', '--date=short', '--format=- %h %ad %s', $old, '--', $item->{old}) // '');
		my @most = sort { $touched{$b} <=> $touched{$a} || $a cmp $b } keys %touched;
		splice @most, 4 if @most > 4;
		for my $hash (@most) {
			my $about = git($repo, 'log', '-1', '--no-show-signature', '--date=short', '--format=%h %ad %s%n%b', $hash) // next;
			$about = substr($about, 0, 600) . ' [cut]' if length $about > 600;
			$about =~ s/\s+\z//;
			$about =~ s/^/> /mg;
			$text .= "\nWrote $touched{$hash} of the lines changed here:\n$about\n";
		}
		$text .= "\n";
	}
	$text .= "No changed file existed before.\n" if !@known;
	spew($file, $text);
}

sub rule_files {
	my ($change, $files) = @_;
	my %exists = map { $_ => 1 } split /\0/, git($repo, 'ls-tree', '-r', '-z', '--name-only', $change->{tree}) // '';
	my @rules = grep { m{^\.claude/(?:CLAUDE\.md|rules/.+\.md)\z} } sort keys %exists;
	my %dirs = ('' => 1);
	my %beside;
	for my $item (@$files) {
		my $dir = $item->{path} =~ m{^(.*/)} ? $1 : '';
		$beside{$dir} = 1;
		while ($dir ne '') {
			$dirs{$dir} = 1;
			$dir =~ s{[^/]+/\z}{};
		}
	}
	for my $dir (sort keys %dirs) {
		push @rules, grep { $exists{$_} } map { "$dir$_" } 'CLAUDE.md', 'AGENTS.md', 'REVIEW.md', 'CONTRIBUTING.md';
		push @rules, grep { $exists{$_} } "${dir}README.md" if $beside{$dir} && $dir ne '';
	}
	return @rules;
}

sub write_change {
	my ($file, $change, $files, $shown, $size) = @_;
	my %word = (A => 'new', D => 'deleted', R => 'renamed', C => 'copied', T => 'type changed', M => 'changed');
	my %changed = map { $_->{path} => 1 } @$files;
	my $text = "# The change\n\n"
		. "Code: $change->{root}\n"
		. ($change->{trial} ? "Second copy, for wrong versions: $change->{trial}\n" : '')
		. 'Size: ' . $size->{name} . " ($size->{lines} changed lines in $size->{files} files)\n"
		. "Diff: diff.patch beside this file\n"
		. ($change->{root} eq $repo ? "This is the project itself: read it, run nothing.\n"
			: 'Installed dependencies in the copy: ' . (join(', ', map { shown_name($_) } @{ $change->{installed} }) || 'none') . "\n")
		. "\n"
		. "## Changed files\n\nPaths are relative to the code. \"Line\" is where the file starts in diff.patch.\n\n"
		. "| File | State | + | - | Line |\n| :- | :- | -: | -: | -: |\n";
	for my $item (@$files) {
		my $state = $word{ $item->{status} } // 'changed';
		$state .= ' from ' . shown_name($item->{old}) if $item->{old} ne $item->{path};
		$state .= ', binary' if $item->{binary};
		my $line = $item->{generated} ? 'generated, left out' : $shown->{ $item->{path} };
		$text .= '| ' . shown_name($item->{path}) . " | $state | $item->{added} | $item->{deleted} | $line |\n";
	}
	$text .= "\n## Project rules\n\n";
	my @rules = rule_files($change, $files);
	$text .= join '', map { '- ' . shown_name($_) . ($changed{$_} ? ' (changed by this diff)' : '') . "\n" } @rules;
	$text .= "None found.\n" if !@rules;
	spew($file, $text);
}

sub write_state {
	my ($dir, $change) = @_;
	my $base = $change->{reviewed_base} // $change->{base};
	spew("$dir/state", "base\t$base\nhead\t$change->{head}\ntree\t$change->{tree}\n"
		. ($change->{root} eq $repo ? '' : "copy\t$change->{root}\n") . ($change->{trial} ? "second\t$change->{trial}\n" : ''));
}

sub stamp {
	my @t = gmtime $_[0];
	return sprintf '%04d-%02d-%02d %02d:%02d UTC', $t[5] + 1900, $t[4] + 1, @t[3, 2, 1];
}

# The spec and the plan of the project, as far as they belong to this change:
# named with --spec, or by the user when the diff leaves them as they are, or with
# a usual name and changed by the diff. The others only when they are few.
sub specs {
	my (@messages) = @_;
	my %changed = map { $_->{path} => 1 } @$files;
	my $said = join "\n", map { $_->{text} } @messages;
	utf8::encode($said);
	my @documents = grep { $_ =~ $DOCUMENT } split /\0/, git($repo, 'ls-tree', '-r', '-z', '--name-only', $change->{tree}) // '';
	my @odd = map { shown_name($_) } grep { shown_name($_) ne $_ } @documents;
	push @notes, @odd . " document(s) with control characters in the name are left out, such as $odd[0]." if @odd;
	@documents = grep { shown_name($_) eq $_ } @documents;
	my %is = map { $_ => 1 } grep { !$changed{$_} && $said =~ m{(?<![\w./-])(?:\./)?\Q$_\E(?![\w/-])} } @documents;
	for my $given (@{ $opt{spec} }) {
		(my $path = $given =~ m{^/} ? native($given) : slashes($given)) =~ s{^(?:\Q$repo\E/|\./)}{};
		if (length $path && shown_name($path) eq $path && git_ok($repo, 'cat-file', '-e', "$change->{tree}:$path")) { $is{$path} = 1 }
		else { push @notes, shown_name($given) . " is not among the reviewed files, so the request checker does not get it." }
	}
	my @usual = grep { $_ =~ $SPEC && !$is{$_} } @documents;
	my @others = grep { !$changed{$_} } @usual;
	$is{$_} = 1 for grep { $changed{$_} } @usual;
	if (@others <= $MANY_SPECS) { $is{$_} = 1 for @others }
	else { push @notes, scalar(@others) . ' more documents look like a spec or a plan. The request checker is not told of them: name the right one with --spec.' }
	return map { $_ . ($changed{$_} ? ' (changed by this diff)' : '') } sort keys %is;
}

sub write_request {
	my ($file, $change) = @_;
	my $since = commit($change->{base}) ? commit_time($change->{base}) : 0;
	my $until = !$change->{uncommitted} && $change->{head} ne ($head_now // '') ? commit_time($change->{head}) : undef;
	my $found = ChangeReview::Transcripts::collect($repo, since => $since, until => $until, session => $opt{session});
	my %label = (message => 'message', answer => 'answer to a question', suggestion => 'message suggested by Claude, sent by the user');
	my %shown;
	my $quoted = sub {
		my ($quote) = @_;
		return '' if !defined $quote;
		return "(An answer to the same words of Claude as above.)\n\n" if $shown{$quote}++;
		$quote =~ s/^/> /mg;
		return "Claude's words before this message, NOT a request:\n\n$quote\n\n";
	};
	my $show = sub {
		my $text = join '', map { "### " . stamp($_->{time}) . ", $label{$_->{kind}}\n\n$_->{text}\n\n" . $quoted->($_->{quote}) } @{ $_[0] };
		utf8::encode($text);
		return $text;
	};
	my $text = "# The request\n\nCopied word for word. Some messages may be about other work.\n\n";
	if (@{ $found->{messages} }) {
		$text .= "## The user's messages since the change began\n\n" . $show->($found->{messages});
	}
	else {
		$text .= "NO REQUEST FOUND: no message of the user since the change began is in the transcripts of this project on this computer.\n\n";
	}
	$text .= "## The last messages before that, for context\n\n" . $show->($found->{earlier}) if @{ $found->{earlier} };
	for my $issue (@{ $change->{issues} || [] }) {
		my $part = "## Issue #$issue->{number} that the pull request closes: $issue->{title}\n\n" . ($issue->{body} // '') . "\n\n";
		utf8::encode($part);
		$text .= $part;
	}
	@specs = specs(@{ $found->{earlier} }, @{ $found->{messages} });
	$text .= "## Spec or plan in the project\n\nBelow the user's own words. Paths are relative to the code.\n\n" . join('', map { "- $_\n" } @specs) . "\n" if @specs;
	if (my $pr = $change->{pr}) {
		my $part = "## Pull request description, written by the author of the change\n\n$pr->{title}\n\n" . ($pr->{body} // '') . "\n";
		utf8::encode($part);
		$text .= $part;
	}
	spew($file, $text);
	push @notes, @{ $found->{notes} };
	return $found;
}

sub print_notes { print "Note: $_\n" for @notes }

sub print_summary {
	my $commits = $change->{uncommitted} ? '' : git($repo, 'log', '--no-show-signature', '--format=  %h %s', "$change->{base}..$change->{head}") // '';
	my $count = $commits =~ tr/\n//;
	my @list = split /\n/, $commits;
	splice @list, 20, @list - 20, '  ...' if @list > 20;
	print "Target: $change->{name}\nBase: $change->{base}\nHead: $change->{head}\n";
	print "Commits: $count\n", map { "$_\n" } @list if !$change->{uncommitted};
	print 'Size: ', $size->{name}, " ($size->{lines} changed lines in $size->{files} files)\n";
	my $messages = @{ $found->{messages} };
	print $messages ? "Request: $messages message(s) of the user\n"
		: "Request: NONE FOUND in $found->{files} transcript(s)\n";
	print 'Spec or plan: ', join(', ', @specs), "\n" if @specs;
	print "Pull request: $change->{pr}{url}\n" if $change->{pr};
	print_notes();
	# One reader loses the thread in a large change: two divide the attention.
	print "\nPrompt for change-review:code-reviewer, exactly:\nMaterial: $review\n$_"
		for $size->{name} eq 'large' ? ("Focus: data and time\n", "Focus: user and edges\n") : '';
	print "\nPrompt for change-review:request-checker, exactly:\nMaterial: $request\n";
}
