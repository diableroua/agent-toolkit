package StageLink::Branch;

# Where a branch stands. Facts come first: files, commits, passed reviews.
# What has no fact, such as "the design was begun", comes from the record: one
# line per event in stage-link/stages.tsv of the common git directory, which
# all worktrees share and which is no part of the history.

use strict;
use warnings;
use StageLink::Stages ();

use constant NOWHERE => $^O eq 'MSWin32' ? 'NUL' : '/dev/null';

my @USUAL = ('main', 'master', 'trunk');
my $FIRST = qr/\tcommit \(initial\)/;

sub slashes { (my $path = $_[0]) =~ s{\\}{/}g; return $path }

# Runs git in a directory. Returns its lines, or nothing when it failed.
sub git {
	my ($dir, @args) = @_;
	local $ENV{GIT_OPTIONAL_LOCKS} = 0;
	local $ENV{LC_ALL} = 'C';
	open my $saved, '>&', \*STDERR or return;
	open STDERR, '>', NOWHERE or return;
	my $pid = open my $pipe, '-|', 'git', '-C', $dir, '-c', 'core.quotepath=off', @args;
	open STDERR, '>&', $saved;
	return if !$pid;
	binmode $pipe;
	my @lines = <$pipe>;
	close $pipe;
	return if $?;
	s/\r?\n\z// for @lines;
	return wantarray ? @lines : $lines[0];
}

# The repository of a directory, or nothing: its folder, the git directory that
# its worktrees share, the branch and the default branch.
sub open_repo {
	my ($dir) = @_;
	$dir = slashes($dir);
	my ($top, $common) = git($dir, 'rev-parse', '--path-format=absolute', '--show-toplevel', '--git-common-dir') or return;
	return if !defined $common;
	my $branch = git($dir, 'symbolic-ref', '--quiet', '--short', 'HEAD') // '';
	my %ref = map { /^(\S+) ?(\S*)/ ? ($1 => $2) : () } git($dir, 'for-each-ref', '--format=%(refname) %(symref)',
		'refs/remotes/origin/HEAD', map { ("refs/heads/$_", "refs/remotes/origin/$_") } @USUAL);
	my ($default) = ($ref{'refs/remotes/origin/HEAD'} // '') =~ m{^refs/remotes/origin/(.+)};
	($default) = grep { exists $ref{"refs/heads/$_"} || exists $ref{"refs/remotes/origin/$_"} } @USUAL if !defined $default;
	if (!defined $default) {
		# No usual name: the configured one, or the branch that has the first commit.
		my $wanted = git($dir, 'config', 'init.defaultBranch') // '';
		my @names = branches({ dir => $dir });
		($default) = ((grep { $_ eq $wanted } @names), grep { first_entry({ common => $common }, $_) =~ $FIRST } @names);
	}
	return { dir => $dir, top => $top, common => $common, branch => $branch, default => $default // $branch,
		main => $common =~ m{(.+)/\.git\z} ? $1 : undef, worktree => ($common ne "$top/.git" ? 1 : 0) };
}

sub record_file { return "$_[0]{common}/stage-link/stages.tsv" }

sub note {
	my ($repo, $session, $commit, $stage, $what, $text) = @_;
	mkdir "$repo->{common}/stage-link";
	s/[\t\r\n]+/ /g for grep { defined } $text;
	my $line = join("\t", time, $session // '', $repo->{branch}, $commit // '', $stage, $what, $text // '') . "\n";
	open my $out, '>>:raw', record_file($repo) or return;
	# One write, as other sessions add their lines too.
	syswrite $out, $line;
	close $out;
}

sub notes {
	my ($repo) = @_;
	open my $in, '<:raw', record_file($repo) or return;
	my @notes;
	while (my $line = <$in>) {
		$line =~ s/\r?\n\z//;
		my %note;
		@note{qw(time session branch commit stage what text)} = split /\t/, $line, 7;
		push @notes, \%note if defined $note{what};
	}
	return @notes;
}

sub branches { return git($_[0]{dir}, 'for-each-ref', '--format=%(refname:short)', 'refs/heads') }

sub first_entry {
	my ($repo, $branch) = @_;
	open my $in, '<', "$repo->{common}/logs/refs/heads/$branch" or return '';
	return <$in> // '';
}

# When a branch was made and from which commit, from its reflog.
sub birth { return first_entry(@_) =~ /^\w+ (\w+) .*> (\d+) [+-]\d+\t/ ? ($2, $1) : (0, '') }

# The one branch that an event on the default branch was about, or ''. A design,
# a plan or a consent comes before its branch: it goes to the first one made
# from that commit afterwards, and to no other. Any other stage needs a branch
# that is there: it was begun in the main folder for a branch in a worktree.
# Where two could be meant, it is neither: then a question more is asked.
sub heir {
	my ($repo, $note) = @_;
	my (%born, %alive);
	for my $name (grep { $_ ne $repo->{default} } branches($repo)) {
		$alive{$name} = 1;
		my ($time, $from) = birth($repo, $name);
		$born{$name} = $time if $from eq $note->{commit};
	}
	# A deleted branch has no reflog, but it may have left events. Where it came
	# from is not known then: it counts as one that was made from here.
	for (notes($repo)) {
		next if $_->{branch} eq '' || $_->{branch} eq $repo->{default} || $alive{ $_->{branch} };
		$born{ $_->{branch} } //= $_->{time};
	}
	my @before = grep { $alive{$_} && $born{$_} < $note->{time} } keys %born;
	if ($note->{what} eq 'begun' && $note->{stage} !~ /^(?:design|plan)\z/ && @before) { return @before == 1 ? $before[0] : '' }
	my @after = sort { $born{$a} <=> $born{$b} } grep { $born{$_} >= $note->{time} } keys %born;
	return @after == 1 || @after && $born{ $after[0] } < $born{ $after[1] } ? $after[0] : '';
}

sub in_default { my ($repo, $commit) = @_; return git($repo->{dir}, 'for-each-ref', "--contains=$commit", "refs/heads/$repo->{default}") }

# The commits that came into the default branch by a merge after its question,
# the latest first. One that stopped at a conflict counts once it is there.
sub settled {
	my ($repo) = @_;
	my %seen;
	my @notes = grep { $_->{what} =~ /^(?:merge|conflict)\z/ && !$seen{"$_->{what} $_->{commit}"}++ } reverse notes($repo);
	splice @notes, 100 if @notes > 100;
	return map { $_->{commit} } grep { $_->{what} eq 'merge' || in_default($repo, $_->{commit}) } @notes;
}

# The working trees of the repository: { path, branch }.
sub trees {
	my ($repo) = @_;
	return { path => $repo->{top}, branch => $repo->{branch} } if !-d "$repo->{common}/worktrees";
	my @trees;
	for (git($repo->{dir}, 'worktree', 'list', '--porcelain')) {
		if (/^worktree (.+)/) { push @trees, { path => $1, branch => '' } }
		elsif (/^branch refs\/heads\/(.+)/ && @trees) { $trees[-1]{branch} = $1 }
	}
	return @trees;
}

# Where $branch at commit $tip stands, against commit $base of the default
# branch and without what @settled holds: { small, lines, commits,
# done => {stage => what shows it}, begun, left => {stage => reason},
# grown => {stage => size of a consent that does not hold any more},
# failed => {stage => 1}, unfinished, ledger, marked }
sub look {
	my ($repo, $branch, $tip, $base, @settled) = @_;
	my $dir = $repo->{dir};
	my $fork = git($dir, 'merge-base', $base, $tip) // $base;
	my (@order, %parents, %tree);
	for (git($dir, 'log', '--no-show-signature', '--topo-order', '--ignore-missing', '--format=%H %T %P', "$fork..$tip", @settled ? ('--not', @settled) : ())) {
		my ($commit, $tree, @from) = split ' ';
		push @order, $commit;
		($tree{$commit}, $parents{$commit}) = ($tree, \@from);
	}
	my ($lines, $counted, @files, %new, %seen) = (0, 0);
	# Of the default branch only what is still open counts, not the merges settled before.
	my @size = $branch eq $repo->{default} ? ('log', '--format=', '--no-merges', '--ignore-missing') : ('diff');
	for (git($dir, @size, '--raw', '--numstat', '--no-renames', "$fork..$tip", @size > 1 && @settled ? ('--not', @settled) : ())) {
		if (/^:.* ([A-Z])\d*\t(.+)/) { $new{$2} ||= $1 eq 'A'; next }
		my ($added, $removed, $file) = split /\t/ or next;
		my $again = $seen{$file}++;
		push @files, $file if !$again;
		next if $file =~ $StageLink::Stages::ASIDE;
		$counted++ if !$again;
		$lines += $_ eq '-' ? $StageLink::Stages::SMALL{lines} + 1 : $_ for $added, $removed;
	}
	my %look = (small => @order && $lines <= $StageLink::Stages::SMALL{lines} && $counted <= $StageLink::Stages::SMALL{files},
		lines => $lines, commits => scalar @order, done => {}, begun => {}, left => {}, grown => {}, failed => {});
	my $done = $look{done};

	my ($born, $from) = birth($repo, $branch);
	my %own = map { $_ => 1 } @order;
	for my $note (grep { $_->{what} =~ /^(?:begun|left out)\z/ } notes($repo)) {
		my $stage = $note->{stage};
		# On the default branch an event belongs to its commit, and before a
		# branch is made from there, to that one branch.
		next if $note->{branch} eq $repo->{default} || $note->{branch} eq ''
			? !($own{ $note->{commit} } || $branch ne $repo->{default} && $from ne '' && $note->{commit} eq $from && heir($repo, $note) eq $branch)
			: $note->{branch} ne $branch || $note->{time} < $born;
		if ($note->{what} eq 'begun') { $look{begun}{$stage} = $note; next }
		my ($size, $reason) = $note->{text} =~ /^up to (\d+) lines: (.*)/ or next;
		delete $look{$_}{$stage} for 'left', 'grown';
		if ($lines <= $size) { $look{left}{$stage} = $reason }
		else { $look{grown}{$stage} = $size }
	}
	# Not "is in the default branch": that holds for a new branch too.
	$done->{merge} = "in $repo->{default}" if !@order && grep { $_->{what} =~ /^(?:merge|conflict)\z/ && $_->{commit} eq $tip } notes($repo);

	my (%text, $tasks);
	my @texts = grep { /\.md\z/i } @files;
	if (@texts) {
		for (git($dir, 'grep', '-n', '-I', '-E', "$StageLink::Stages::PLAN|^\\*\\*(Spec|Proof):\\*\\*|^### Task [0-9]", $tip, '--', @texts)) {
			my ($file, $text) = /^\w+:(.+?):\d+:(.*)/ or next;
			if ($text =~ /$StageLink::Stages::PLAN/) { $text{$file}{plan} = 1 }
			elsif ($text =~ /^\*\*Spec:\*\*\s*\W*([\w.\/ -]+\.\w+)/) { $text{$file}{spec} //= $1 }
			elsif ($text =~ /^### Task/) { $text{$file}{tasks}++ }
			elsif (index($text, $StageLink::Stages::MARK) == 0) { $look{marked}++ }
		}
		# An edit of a document that was there is no design and no plan of this branch.
		my ($plan) = grep { $new{$_} && $text{$_}{plan} && $text{$_}{tasks} } sort keys %text;
		($done->{plan}, $tasks) = ($plan, $text{$plan}{tasks}) if defined $plan;
		my ($design) = ((map { $_ // () } defined $plan ? $text{$plan}{spec} : ()), grep { $new{$_} && m{(?:^|/)specs?(?:/|\.\w+\z)|design\.\w+\z}i } @texts);
		$done->{design} = $design if defined $design;
	}
	my %words = map { $_ => 1 } grep { defined } @$done{qw(design plan)};
	$done->{build} = @order . ' commit(s)' if grep { !$words{$_} } @files;
	(@look{qw(ledger unfinished)}) = ledger($repo, $branch, $done->{plan}, $tasks) if @order || $branch eq $repo->{branch};
	# Tasks are left: the build goes on, whatever it has committed.
	delete $done->{build} if $look{unfinished};
	for my $stage (grep { $_->{record} && @order } @StageLink::Stages::LIST) {
		my ($file, $which) = @{ $stage->{record} };
		my ($open, $last) = results("$repo->{common}/$file", \@order, \%parents, \%tree);
		if ($which eq 'every' ? !$open : $last eq 'passed') { $done->{ $stage->{id} } = 'passed' }
		elsif ($last eq 'failed') { $look{failed}{ $stage->{id} } = 1 }
	}
	return \%look;
}

# How many commits no passed result covers, and the last result for one of them
# ('' when there is none). A result covers the commit it names
# or one with the same files, and what lies between it and its own base. Merge
# commits are left out. (The rule of change-review, for its file of results.)
sub results {
	my ($file, $order, $parents, $tree) = @_;
	my (%last, %own);
	$own{$_} = $own{ $tree->{$_} } = 1 for @$order;
	my $latest = '';
	if (open my $in, '<', $file) {
		while (my $line = <$in>) {
			$line =~ s/\s+\z//;
			my (undef, $status, $base, $head, $files) = split /\t/, $line;
			next if !defined $files;
			$last{"$head $files"} = [$status, $base, $head, $files];
			$latest = $status if $own{$head} || $own{$files};
		}
	}
	my $walk = sub {
		my ($from, $stop) = @_;
		my %seen;
		while (@$from) {
			my $commit = shift @$from;
			next if $seen{$commit} || !$parents->{$commit} || $stop->{$commit};
			$seen{$commit} = 1;
			push @$from, @{ $parents->{$commit} };
		}
		return \%seen;
	};
	my %covered;
	for my $result (grep { $_->[0] eq 'passed' } values %last) {
		my (undef, $base, $head, $files) = @$result;
		for my $commit (grep { $_ eq $head || $tree->{$_} eq $files } @$order) {
			%covered = (%covered, %{ $walk->([$commit], $walk->([$base], {})) });
		}
	}
	return (scalar(grep { !$covered{$_} && @{ $parents->{$_} } < 2 } @$order), $latest);
}

# The stages of one branch that it still needs, in order: [stage, state], where
# state is open, begun, unfinished, failed, left out or not available.
sub open_stages {
	my ($look, $on) = @_;
	my @open;
	my $later = 0;
	for my $stage (reverse @StageLink::Stages::LIST) {
		my ($id, $needed) = @$stage{qw(id needed)};
		my $begun = $look->{begun}{$id};
		my $state = $look->{done}{$id} ? '' : exists $look->{left}{$id} ? 'left out'
			: $id eq 'build' && $look->{unfinished} ? 'unfinished' : $look->{failed}{$id} ? 'failed'
			: $needed eq 'milestone' || $needed eq 'large' && $look->{small} || $needed eq 'marked' && !$look->{marked} ? ''
			: !$on->{ $stage->{plugin} } ? 'not available'
			# A design in the conversation leaves no file: what came after it shows that it ended.
			: $begun && $later && $needed eq 'large' ? '' : $begun ? 'begun' : 'open';
		$later ||= $begun || $look->{done}{$id} && $id ne 'merge';
		unshift @open, [$stage, $state] if $state;
	}
	return @open;
}

# The stages that a merge would miss, as in open_stages. One that was begun is
# taken as done when its plugin keeps no result for every commit.
sub missing {
	my ($look, $on) = @_;
	return grep {
		my ($stage, $state) = @$_;
		$stage->{id} ne 'merge' && ($state =~ /^(?:open|unfinished|failed)\z/ || $state eq 'begun' && ($stage->{record} || ['', ''])->[1] eq 'every');
	} open_stages($look, $on);
}

# The next stage: the first open one behind what was done or begun last.
sub next_stage {
	my ($look, $on) = @_;
	my %state = map { $_->[0]{id} => $_->[1] } open_stages($look, $on);
	my $next;
	for my $stage (@StageLink::Stages::LIST) {
		my $id = $stage->{id};
		if ($look->{done}{$id} || $look->{begun}{$id}) { undef $next }
		$next //= $stage if ($state{$id} // '') =~ /^(?:open|begun|unfinished|failed)\z/;
	}
	return $next;
}

# A stage with what there is to say about its state.
sub in_words {
	my ($look, $stage, $state) = @_;
	my $id = $stage->{id};
	my $more = $state eq 'left out' ? $look->{left}{$id} : $state eq 'not available' ? "$stage->{plugin} is not on here"
		: $state eq 'unfinished' ? $look->{unfinished} : $state eq 'failed' ? 'its last result: failed'
		: $look->{grown}{$id} ? "left out for up to $look->{grown}{$id} changed lines, now $look->{lines}" : undef;
	return $id . (defined $more ? " ($more)" : '');
}

# One line about a branch for Claude.
sub describe {
	my ($repo, $branch, $look, $on) = @_;
	my @open = open_stages($look, $on);
	my %open = map { $_->[0]{id} => $_->[1] } @open;
	my @done = map { my $id = $_->{id}; $look->{done}{$id} ? "$id ($look->{done}{$id})" : $look->{begun}{$id} && !$open{$id} ? $id : () } @StageLink::Stages::LIST;
	my %by;
	push @{ $by{ $_->[1] } }, in_words($look, @$_) for @open;
	return "Branch $branch" . ($look->{small} && $look->{commits} ? ', a small change' : '') . ': '
		. join('; ', @done ? 'done: ' . join(', ', @done) : (), $look->{ledger} && !$look->{unfinished} ? $look->{ledger} : (),
			map { $by{$_} ? "$_: " . join(', ', @{ $by{$_} }) : () } 'left out', 'begun', 'unfinished', 'failed', 'open', 'not available') . '.';
}

# The ledgers of Superpowers in a working tree.
sub ledgers { my ($top) = @_; $top =~ s/([\\ \[\]{}*?~'"])/\\$1/g; return glob "$top/.superpowers/sdd/*/progress.md" }

# How far the ledgers of a branch are, in words, and the same once more when
# tasks are left. A ledger names its plan in the first line. It can lie in any
# working tree, as a build is often merged from another one. One that names no
# plan belongs to the branch of its working tree.
sub ledger {
	my ($repo, $branch, $plan, $tasks) = @_;
	my (@said, $left);
	for my $tree (trees($repo)) {
		for my $file (ledgers($tree->{path})) {
			open my $in, '<', $file or next;
			my @lines = <$in>;
			close $in;
			my ($of) = ($lines[0] // '') =~ m{plan:\s*[`"']?(?:.*[/\\])?([^/\\`"']+?)[`"']?\s*\z};
			next if defined $of ? !defined $plan || $plan !~ m{(?:^|/)\Q$of\E\z} : $tree->{branch} ne $branch;
			my %done = map { /^\W*Task (\d+): complete/ ? ($1 => 1) : () } @lines;
			push @said, "ledger $file: " . (%done ? 'tasks complete: ' . join ' ', sort { $a <=> $b } keys %done : 'no task complete') . ($tasks ? " of $tasks" : '');
			$left = 1 if keys %done < ($tasks // 1e9);
		}
	}
	my $said = join '; ', @said;
	return ($said, $left ? $said : undef);
}

1;
