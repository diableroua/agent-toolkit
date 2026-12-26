#!/usr/bin/env perl

# Before a command (PreToolUse for Bash, PowerShell and, with the argument
# "agent", for Agent), in repositories developed by the process:
# - a merge or push into the default branch becomes a question that names the
#   stages that are missing or were left out;
# - "stage.pl leave-out" becomes a question, so that no stage is left out
#   without a yes;
# - the final reviewer of Superpowers is refused where change-review does it;
# - the ledgers of Superpowers are copied before a command that may delete them.
# After a merge (PostToolUse, or PostToolUseFailure when something else in the
# command failed) it notes that the merge really happened.
# When a command brings something into the default branch and what it is cannot
# be read, it asks. Silent in every other case. Its own errors stop nothing.

use strict;
use warnings;
no warnings 'once';
BEGIN { unshift @INC, $0 =~ m{(.*)[/\\]} ? $1 : '.' }
use StageLink::Settings ();

local $SIG{__WARN__} = sub { };
my $input = do { local $/; <STDIN> } // '';
# A cheap look first: most commands have nothing to do with this.
exit 0 if $input !~ (($ARGV[0] // '') eq 'agent' ? qr/Senior/ : qr/(?:merge|push|pull|worktree|clean|stage\.pl)\b|(?:\b|\\n)(?:rm|rmdir|Remove-Item|del|ri|rd)\b/i);
my ($call, $after, %repo, %asked, @questions, $refused, $saved, $names_branch);
eval { main(); 1 };
exit 0;

sub main {
	require JSON::PP;
	require StageLink::Branch;
	require StageLink::Text;
	$call = JSON::PP->new->utf8->decode($input);
	my $cwd = $call->{cwd} // '.';
	utf8::encode($cwd);
	$cwd = StageLink::Branch::slashes($cwd);
	return reviewer($cwd) if defined $call->{tool_input}{prompt};
	my $text = $call->{tool_input}{command} // return;
	utf8::encode($text);
	$after = $call->{hook_event_name} =~ /^PostToolUse/;
	# The folder is the one after the command here. All worktrees share one record,
	# so it is enough to look there, and in other repositories that are named.
	settle(repo_of($cwd)) if $after;
	require StageLink::Shell;
	StageLink::Shell::run_through($text, ($call->{tool_name} // '') eq 'PowerShell', { dir => $cwd }, \&command);
	return if $after;

	return decide('deny', "stage-link: $refused") if defined $refused;
	push @questions, join(' ', map { $asked{$_}{text} } sort keys %asked) . ' Confirm to go on like this.' if %asked;
	if (@questions) {
		my $reason = 'stage-link: ' . join(' ', @questions);
		# change-review asks about an unreviewed commit too. There is one prompt, but
		# it shows the words of whichever hook was faster, so these come beside it.
		return decide('ask', $reason, (grep { $_->{beside} } values %asked) ? $reason : undef);
	}
	my $script = quotemeta StageLink::Text::script();
	decide('allow', 'stage-link: its own record') if StageLink::Branch::slashes($text) =~ /\A\s*$script (?:status|decline(?: [\w-]+)+)\s*\z/ && StageLink::Settings::of($cwd);
}

sub decide {
	my ($decision, $reason, $warning) = @_;
	StageLink::Text::say($call, '', $warning, permissionDecision => $decision, permissionDecisionReason => $reason);
}

sub reviewer {
	my ($cwd) = @_;
	return if $call->{tool_input}{prompt} !~ $StageLink::Stages::REVIEWER;
	my $settings = StageLink::Settings::of($cwd) or return;
	decide('deny', 'stage-link: in this project the final review is change-review:review over the whole branch. It takes the place of this reviewer. Start that skill instead.') if $settings->{on}{'change-review'};
}

# One command of the line. $scope lives as long as its shell: the folder, and
# the branch that each working tree is on by then. "\0" in a word is something
# that only the shell knows. The options are read as in guard-merge.pl of
# change-review.
sub command {
	my ($words, $scope) = @_;
	my ($program, @words) = StageLink::Shell::program(@$words) or return;
	if ($program =~ /^(?:cd|chdir|pushd|set-location|push-location|sl)\z/) {
		my ($to) = grep { !/^-/ } @words;
		@$scope{qw(dir unsure)} = folder($scope->{dir}, $to) if defined $to;
	}
	elsif (my ($text, $powershell) = StageLink::Shell::nested($program, @words)) {
		StageLink::Shell::run_through($text, $powershell, $program eq 'eval' ? $scope : {%$scope}, \&command);
	}
	elsif ($program eq 'git') { git_command($scope, @words) }
	elsif ($after) { return }
	elsif ($program eq 'gh') { pull_request($scope, @words) }
	elsif ($program eq 'perl') { own_script($scope, @words) }
	elsif ($program =~ /^(?:rm|remove-item|del|ri|rd|rmdir)\z/) {
		save_ledgers($scope->{dir}) if grep { /^-\w*r/i || /superpowers|progress\.md/ } @words;
	}
}

# Where a change of folder leads, and whether that is a guess: a folder in a
# variable is taken for the main checkout, where a merge happens, and after one
# that is not there the shell stays where it was.
sub folder {
	my ($from, $to) = @_;
	if (index($to, "\0") >= 0) {
		my $repo = repo_of($from) or return ($from, 1);
		return ($repo->{main} // $from, 1);
	}
	$to = StageLink::Branch::slashes($to) if $to =~ /^[A-Za-z]:\\/ || $^O =~ /cygwin|msys|MSWin/;
	$to =~ s{^~(?=/|\z)}{$ENV{HOME} // '~'}e;
	$to = "$from/$to" if $to !~ m{^(?:/|[A-Za-z]:)};
	return -d $to ? ($to, 0) : ($from, 1);
}

# The repository of a folder, if it is developed by the process.
sub repo_of {
	my ($dir) = @_;
	return $repo{$dir} if exists $repo{$dir};
	my $settings = StageLink::Settings::of($dir) or return $repo{$dir} = undef;
	my $repo = StageLink::Branch::open_repo($dir);
	$repo->{settings} = $settings if $repo;
	return $repo{$dir} = $repo;
}

sub ref_of { my ($repo, $name) = @_; return $name !~ /^-/ ? StageLink::Branch::git($repo->{dir}, 'rev-parse', '--verify', '--quiet', "$name^{commit}") : undef }

sub git_command {
	my ($scope, @args) = @_;
	my ($dir, $unsure) = @$scope{qw(dir unsure)};
	while (@args && $args[0] =~ /^-/) {
		my $option = shift @args;
		if ($option =~ /^(?:-C|--git-dir)\z/) { ($dir, $unsure) = folder($dir, shift(@args) // return) }
		elsif ($option =~ /^--git-dir=(.*)/) { ($dir, $unsure) = folder($dir, $1) }
		elsif ($option =~ /^(?:-c|--work-tree|--namespace|--config-env)\z/) { shift @args }
	}
	$dir =~ s{/\.git/?\z}{};
	my $verb = shift @args // return;
	$names_branch = 1 if "$verb @args" =~ /^(?:branch --show-current|rev-parse --abbrev-ref HEAD|symbolic-ref .*HEAD)\z/;
	return save_ledgers($dir) if !$after && ($verb eq 'clean' || $verb eq 'worktree' && ($args[0] // '') eq 'remove');
	return if $verb !~ ($after ? qr/^(?:merge|pull)\z/ : qr/^(?:checkout|switch|commit|merge|pull|push)\z/);
	my $repo = repo_of($dir) or return;
	return settle($repo) if $after;
	# On a branch in a folder that is a guess: it may be the default one.
	my ($key, $last) = map { "$_ $repo->{top}" } 'branch', 'last branch';
	my $current = $scope->{$key} // ($unsure ? $repo->{default} : $repo->{branch});

	my $before = !(grep { $_ eq '-' } @args) ? '' : $scope->{$last} // StageLink::Branch::git($dir, 'rev-parse', '--abbrev-ref', '@{-1}') // '';
	if ($verb eq 'checkout' || $verb eq 'switch') {
		return if grep { $_ eq '--' } @args;
		my $new = grep { /^-(?:b|B|c|C)\z|^--(?:force-)?create\z|^--orphan\z/ } @args;
		my ($name) = grep { !/^-./ } @args;
		if (grep { /^(?:-d|--detach)\z/ } @args) { $name = '' }
		return if !defined $name;
		$name = $before if $name eq '-';
		# "git checkout notes.txt" restores a file and moves nowhere.
		return if !$new && $name ne '' && index($name, "\0") < 0 && !ref_of($repo, "refs/heads/$name") && !ref_of($repo, "refs/remotes/origin/$name");
		@$scope{$key, $last} = (index($name, "\0") >= 0 ? $repo->{default} : $name, $current);
	}
	elsif ($verb eq 'commit') { $scope->{"commit $current"} = 1 if !grep { $_ eq '--dry-run' } @args }
	elsif ($verb eq 'push') { push_to($repo, $scope, $current, @args) }
	elsif ($current eq $repo->{default}) {
		my @names;
		while (@args) {
			my $arg = shift @args;
			return if $arg =~ /^--(?:abort|quit|continue|dry-run|help)\z/;
			if ($arg =~ /^(?:-m|-F|-s|-X|--message|--file|--strategy|--strategy-option|--into-name|--cleanup)\z/) { shift @args }
			elsif ($arg !~ /^-./) { push @names, $arg }
		}
		if ($verb eq 'pull') {
			my $remote = shift @names // return;
			for (@names) {
				s/^\+|:.*//g;
				$_ = $current if $names_branch && $_ eq "\0";
				$_ = "refs/remotes/$remote/$_" if $remote ne '.' && index($_, "\0") < 0;
			}
			@names = grep { $_ ne "refs/remotes/$remote/$repo->{default}" } @names;
		}
		judge($repo, $scope, $_ eq '-' ? $before : $_, 'merge') for @names;
	}
}

sub push_to {
	my ($repo, $scope, $current, @args) = @_;
	my (@names, $all);
	while (@args) {
		my $arg = shift @args;
		return if $arg =~ /^(?:-n|--dry-run|-d|--delete|--help)\z/;
		$all = 1 if $arg =~ /^--(?:all|branches|mirror)\z/;
		if ($arg =~ /^(?:-o|--push-option|--receive-pack|--exec|--repo)\z/) { shift @args }
		elsif ($arg !~ /^-./) { push @names, $arg }
	}
	shift @names;
	my $default = $repo->{default};
	if ($all) { @names = ($default) }
	elsif (!@names) {
		my $goal = $current eq $default ? '' : StageLink::Branch::git($repo->{dir}, 'rev-parse', '--abbrev-ref', '@{push}') // '';
		@names = "$current:" . ($goal eq "origin/$default" ? $default : $current);
	}
	for my $spec (@names) {
		$spec =~ s/^\+//;
		my ($from, $to) = split /:/, $spec, 2;
		# A name in a variable: none that cannot be the default branch by its known
		# part, and alone it is taken for the current branch.
		if (index($to // $from, "\0") >= 0) {
			my $like = join '.*', map { quotemeta } split /\0/, ($to // $from) =~ s{^refs/heads/}{}r, -1;
			next if $default !~ /\A$like\z/;
			$from = $current if !defined $to;
		}
		next if $from eq '';
		$_ = $current for grep { defined && ($_ eq 'HEAD' || $_ eq '@' || $names_branch && $_ eq "\0") } $from, $to;
		$to = $from if !defined $to || $to eq '';
		$to =~ s{^refs/heads/}{};
		judge($repo, $scope, $from, 'push') if $to eq $default || index($to, "\0") >= 0;
	}
}

# "gh pr merge". Its commit and base come from GitHub.
sub pull_request {
	my ($scope, @args) = @_;
	my (@names, $other);
	while (@args) {
		my $arg = shift @args;
		if ($arg =~ /^(?:-R|--repo)\z/) { $other = shift @args }
		elsif ($arg =~ /^(?:-R|--repo=)(.+)/) { $other = $1 }
		elsif ($arg =~ /^(?:-b|--body|-F|--body-file|-t|--subject|-A|--author-email|--match-head-commit)\z/) { shift @args }
		elsif ($arg =~ /^(?:--disable-auto|--help|-h)\z/) { return }
		elsif ($arg !~ /^-/) { push @names, $arg }
	}
	return if @names < 2 || "@names[0, 1]" ne 'pr merge';
	my $repo = repo_of($scope->{dir}) or return;
	if (defined $other && index($other, "\0") < 0) {
		# Another repository than this one has its own settings, which are not here.
		my $url = StageLink::Branch::git($repo->{dir}, 'config', 'remote.origin.url') // '';
		my ($name) = $other =~ m{([^/:]+/[^/]+?)(?:\.git)?/?\z};
		return if defined $name && $url =~ m{^(?:\w+://|[^/:]{2,}:).*?([^/:]+/[^/]+?)(?:\.git)?/?\z} && lc $1 ne lc $name;
	}
	my $name = $names[2];
	my @pr = grep { index($_ // '', "\0") >= 0 } $name, $other;
	my ($head, $branch, $base) = @pr ? () : gh($repo->{dir}, defined $name ? $name : (), defined $other ? ('--repo', $other) : ());
	return if defined $base && $base ne $repo->{default};
	judge($repo, $scope, $head // "\0", 'push', defined $branch ? "$branch (pull request)" : 'the pull request', $branch);
}

sub gh {
	my ($dir, @args) = @_;
	my $out;
	eval {
		local $SIG{ALRM} = sub { die "timeout\n" };
		alarm 8;
		open my $err, '>&', \*STDERR;
		open STDERR, '>', StageLink::Branch::NOWHERE();
		chdir $dir;
		my $pid = open my $pipe, '-|', 'gh', 'pr', 'view', @args, '--json', 'headRefOid,headRefName,baseRefName', '--jq', '[.headRefOid,.headRefName,.baseRefName]|join(" ")';
		open STDERR, '>&', $err;
		if ($pid) { $out = <$pipe>; close $pipe }
		alarm 0;
	};
	my @found = split ' ', $out // '';
	return @found == 3 ? @found : ();
}

# What $what (a branch or commit) misses on its way into the default branch. A
# push is measured against the remote one, less what came in by a merge that
# went through this question.
sub judge {
	my ($repo, $scope, $what, $way, $title, $branch) = @_;
	my ($dir, $default) = @$repo{qw(dir default)};
	($branch //= $what) =~ s{^(?:refs/heads/|(?:refs/remotes/)?origin/)}{};
	$title //= $branch;
	my $tip = index($what, "\0") < 0 ? ref_of($repo, $what) : undef;
	if (!defined $tip) {
		$title =~ s/\0/.../g;
		$asked{$title} = { text => ($title eq '...' ? 'this command brings something into' : "$title goes into") . " $default, and its commits cannot be read here, so no stage could be checked." };
		return;
	}
	my $remote = ref_of($repo, "refs/remotes/origin/$default");
	my ($base, @settled) = ref_of($repo, "refs/heads/$default") // $remote // return;
	if ($way eq 'push' && defined $remote) {
		$base = $remote;
		@settled = StageLink::Branch::settled($repo);
	}
	push @settled, $remote if defined $remote;
	my $made = $scope->{"commit $branch"};
	return if !$made && !StageLink::Branch::git($dir, 'rev-list', '--no-merges', '--ignore-missing', '-n', 1, $tip, '--not', $base, @settled);
	my $look = StageLink::Branch::look($repo, $branch, $tip, $base, @settled);
	my $on = $repo->{settings}{on};
	my @missing = StageLink::Branch::missing($look, $on);
	my %missing = map { $_->[0]{id} => 1 } @missing;
	my @open = StageLink::Branch::open_stages($look, $on);
	my ($left, $away) = map { my $state = $_; join ', ', map { StageLink::Branch::in_words($look, @$_) } grep { $_->[1] eq $state } @open } 'left out', 'not available';
	StageLink::Branch::note($repo, $call->{session_id}, $tip, '-', 'merging', ($call->{tool_use_id} // '-') . (@missing ? ' without ' . join(' ', sort keys %missing) : ''))
		if $way eq 'merge';
	return if !@missing && $left eq '' && !$made;
	$asked{$title} = {
		beside => ($missing{review} || $made) && $on->{'change-review'},
		text => ($branch eq $default ? "commits made on $default are pushed" : "$title goes into $default")
			. (@missing ? ' without these stages: ' . join(', ', map { StageLink::Branch::in_words($look, @$_) } @missing) : '') . '.'
			. ($made ? ' This command makes one more commit first, which nothing could check.' : '')
			. ($left ne '' ? " Left out before with a yes: $left." : '')
			. ($away ne '' ? " Not available: $away." : ''),
	};
}

# After a merge: what this call was about to bring in counts as merged only if
# the default branch has it now, or if it stopped at a conflict, once a later
# commit has brought it there. A refused call never comes here.
sub settle {
	my $repo = shift // return;
	my $id = $call->{tool_use_id} // return;
	my @notes = StageLink::Branch::notes($repo);
	my %merged = map { $_->{commit} => 1 } grep { $_->{what} =~ /^(?:merge|conflict)\z/ } @notes;
	for my $note (grep { $_->{what} eq 'merging' && $_->{text} =~ /^\Q$id\E(?: |\z)/ } @notes) {
		next if $merged{ $note->{commit} }++;
		my $what = StageLink::Branch::in_default($repo, $note->{commit}) ? 'merge'
			: (grep { StageLink::Settings::read_file($_) =~ /^$note->{commit}/m } map { "$_/MERGE_HEAD" } $repo->{common}, glob "\Q$repo->{common}\E/worktrees/*") ? 'conflict' : next;
		StageLink::Branch::note($repo, $call->{session_id}, $note->{commit}, '-', $what, $note->{text} =~ / (.*)/ ? $1 : '');
	}
}

sub own_script {
	my ($scope, @words) = @_;
	shift @words while @words && $words[0] !~ m{(?:^|/)stage\.pl\z};
	my (undef, $do, $stage, $lines, @reason) = @words;
	return if ($do // '') !~ /^leave-out\z|\0/;
	my $repo = repo_of($scope->{dir}) or return;
	($_ //= '') =~ s/\0/.../g for $stage, $lines, @reason;
	if ($lines !~ /^\d+\z/ || "@reason" !~ /\w/) { $refused = 'it is ' . StageLink::Text::ask() . '.'; return }
	# No question about a stage that this branch does not need anyway.
	my $tip = ref_of($repo, 'HEAD');
	my $look = $tip && StageLink::Branch::look($repo, $repo->{branch}, $tip, $repo->{default});
	if ($look && $look->{commits} && !grep { $_->[0]{id} eq $stage } StageLink::Branch::open_stages($look, $repo->{settings}{on})) {
		$refused = "there is nothing to leave out. $stage is done or not needed for this branch, so go on without it.";
		return;
	}
	push @questions, "leave out the stage $stage of " . ($repo->{branch} eq $repo->{default} ? "the next branch made from $repo->{default}" : $repo->{branch})
		. ", as long as it has at most $lines changed lines? The reason given: " . substr("@reason", 0, 500);
}

# Copies every ledger of all working trees beside the record. A later copy of
# the same ledger replaces an earlier one.
sub save_ledgers {
	my ($dir) = @_;
	my $repo = $saved++ ? return : repo_of($dir) || return;
	my $folder = "$repo->{common}/stage-link/ledgers";
	for my $tree (StageLink::Branch::trees($repo)) {
		(my $branch = $tree->{branch} || 'detached') =~ s/[^\w.-]/-/g;
		for my $file (StageLink::Branch::ledgers($tree->{path})) {
			my ($plan) = $file =~ m{([^/]+)/progress\.md\z};
			my $text = StageLink::Settings::read_file($file);
			next if $text eq '';
			mkdir $_ for "$repo->{common}/stage-link", $folder;
			open my $out, '>:raw', "$folder/$branch.$plan.md" or next;
			print {$out} $text;
			close $out;
		}
	}
}
