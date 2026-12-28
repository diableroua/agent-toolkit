#!/usr/bin/env perl

# PreToolUse hook for Bash and PowerShell. First, it keeps the agents of this
# plugin inside their copy of the code (see ChangeReview::Cage), and the one that
# works in the project to reading and testing (see ChangeReview::TaskRules).
# Second, it asks for confirmation when a command brings commits without a
# passed review into the default branch: git merge, git push, gh pr merge. Says
# nothing in every other case, its own errors included: a guard that breaks
# ordinary work gets switched off.

use strict;
use warnings;
use File::Spec ();
use FindBin ();
use lib $FindBin::Bin;

local $/ = undef;
my $input = <STDIN> // '';
$/ = "\n";
if ($input =~ /"agent_type"\s*:\s*"change-review:/) {
	my $call = eval { require JSON::PP; JSON::PP->new->utf8->decode($input) } // {};
	if (($call->{agent_type} // '') eq 'change-review:task-reviewer') {
		require ChangeReview::TaskRules;
		print ChangeReview::TaskRules::answer($input);
		exit 0;
	}
	require ChangeReview::Cage;
	print ChangeReview::Cage::answer($input);
	exit 0;
}
exit 0 if ($ENV{CHANGE_REVIEW_GUARD} // '') eq 'off';
# No \b here: in JSON a line break before the word reads "\ngit".
exit 0 if $input !~ /(?:git|gh)(?:\.exe)?\b/i || $input !~ /(?:merge|push)\b/;

eval { main(); 1 } or print STDERR "change-review: $@";
exit 0;

my (@found, %cache);

sub main {
	require JSON::PP;
	require ChangeReview::Git;
	require ChangeReview::Shell;
	my $call = JSON::PP->new->utf8->decode($input);
	my $command = $call->{tool_input}{command} // return;
	return if $command !~ /\b(?:merge|push)\b/;
	utf8::encode($command);
	my $cwd = $call->{cwd} // '.';
	utf8::encode($cwd);

	my $scope = { dir => ChangeReview::Git::slashes($cwd) };
	ChangeReview::Shell::run_through($command, ($call->{tool_name} // '') eq 'PowerShell', $scope, \&command);
	return if !@found;

	my $reason = "change-review: $found[0] Run /change-review:review first, or confirm to go on without it.";
	print JSON::PP->new->utf8->canonical->encode({
		hookSpecificOutput => {
			hookEventName => 'PreToolUse',
			permissionDecision => 'ask',
			permissionDecisionReason => $reason,
		},
	});
}

sub git { return ChangeReview::Git::git(@_) }
sub first_line { return (ChangeReview::Git::lines(git(@_)))[0] }

sub resolve_dir {
	my ($from, $to) = @_;
	# A directory only the shell knows: the one we have is the best guess.
	return $from if index($to, "\0") >= 0;
	$to = ChangeReview::Git::slashes($to) if $to =~ /^[A-Za-z]:\\/ || $^O =~ /cygwin|msys|MSWin/;
	$to =~ s{^~(?=/|\z)}{$ENV{HOME} // '~'}e;
	return $to =~ m{^(?:/|[A-Za-z]:)} ? $to : "$from/$to";
}

sub command {
	my ($words, $scope) = @_;
	my ($program, @words) = ChangeReview::Shell::program(@$words) or return;
	if ($program =~ /^(?:cd|chdir|pushd|set-location|push-location|sl)\z/) {
		my ($to) = grep { !/^-/ } @words;
		$scope->{dir} = resolve_dir($scope->{dir}, $to) if defined $to;
	}
	elsif (my ($text, $powershell) = ChangeReview::Shell::nested($program, @words)) {
		ChangeReview::Shell::run_through($text, $powershell, $program eq 'eval' ? $scope : {%$scope}, \&command);
	}
	elsif ($program eq 'git') { git_command($scope, @words) }
	elsif ($program eq 'gh') { gh_command($scope, @words) }
}

# The branch checked out in a directory once the commands before this one ran.
sub branch_of {
	my ($scope, $dir) = @_;
	return $scope->{"branch $dir"} // ($cache{$dir} //= first_line($dir, 'symbolic-ref', '--short', 'HEAD') // '');
}

sub git_command {
	my ($scope, @args) = @_;
	my $dir = $scope->{dir};
	while (@args && $args[0] =~ /^-/) {
		my $option = shift @args;
		if ($option eq '-C') { $dir = resolve_dir($dir, shift(@args) // return) }
		elsif ($option eq '--git-dir') { $dir = resolve_dir($dir, shift(@args) // return) }
		elsif ($option =~ /^--git-dir=(.*)/) { $dir = resolve_dir($dir, $1) }
		elsif ($option =~ /^(?:-c|--work-tree|--namespace|--config-env)\z/) { shift @args }
	}
	my $verb = shift @args // return;
	return if $verb !~ /^(?:checkout|switch|commit|merge|push)\z/;

	if ($verb eq 'checkout' || $verb eq 'switch') {
		return if grep { $_ eq '--' } @args;
		my $new = grep { /^-(?:b|B|c|C)\z|^--(?:force-)?create\z|^--orphan\z/ } @args;
		my ($name) = grep { !/^-./ } @args;
		return if !defined $name;
		# "git checkout notes.txt" restores a file and moves nowhere.
		return if !$new && $name ne '-' && !git($dir, 'rev-parse', '--verify', '--quiet', "refs/heads/$name")
			&& !git($dir, 'rev-parse', '--verify', '--quiet', "refs/remotes/origin/$name");
		$name = first_line($dir, 'rev-parse', '--abbrev-ref', '@{-1}') // '' if $name eq '-';
		$scope->{"start $dir $name"} = tip($scope, $dir, branch_of($scope, $dir)) if $new;
		$scope->{"branch $dir"} = $name;
	}
	elsif ($verb eq 'commit') {
		return if grep { $_ eq '--dry-run' } @args;
		$scope->{ 'commit ' . $dir . ' ' . branch_of($scope, $dir) } = 1;
	}
	elsif ($verb eq 'merge') { merge($scope, $dir, @args) }
	else { push_to($scope, $dir, @args) }
}

sub tip {
	my ($scope, $dir, $branch) = @_;
	return $scope->{"start $dir $branch"} // ($branch eq '' || $branch eq branch_now($dir) ? 'HEAD' : "refs/heads/$branch");
}

sub branch_now { return branch_of({}, $_[0]) }

sub merge {
	my ($scope, $dir, @args) = @_;
	my @names;
	while (@args) {
		my $arg = shift @args;
		return if $arg =~ /^--(?:abort|quit|continue)\z/;
		if ($arg =~ /^(?:-m|-F|-s|-X|--message|--file|--strategy|--strategy-option|--into-name|--cleanup)\z/) { shift @args }
		elsif ($arg !~ /^-./) { push @names, $arg }
	}
	my $default = ChangeReview::Git::default_branch($dir) // return;
	return if branch_of($scope, $dir) ne $default;
	@names = ('@{upstream}') if !@names;
	my $merged = $scope->{"merged $dir"} // [];
	$scope->{"merged $dir"} = [@$merged, @names];
	# What the branch already holds is not brought in by the merge.
	my @known = ("refs/remotes/origin/$default", tip($scope, $dir, $default));
	judge($dir, $default, \@known, [map { ref_for($scope, $dir, $_) } @names]);
}

sub push_to {
	my ($scope, $dir, @args) = @_;
	my (@names, $all);
	while (@args) {
		my $arg = shift @args;
		return if $arg =~ /^(?:-n|--dry-run|-d|--delete)\z/;
		$all = 1 if $arg =~ /^--(?:all|branches|mirror)\z/;
		if ($arg =~ /^(?:-o|--push-option|--receive-pack|--exec|--repo)\z/) { shift @args }
		elsif ($arg !~ /^-./) { push @names, $arg }
	}
	my $remote = shift @names;
	$remote = 'origin' if !defined $remote || $remote =~ m{[/:\0]};
	my $default = ChangeReview::Git::default_branch($dir, $remote) // return;
	my $branch = branch_of($scope, $dir);

	my @sources;
	if ($all) { @sources = ($default) }
	elsif (!@names) {
		my $goal = first_line($dir, 'rev-parse', '--abbrev-ref', '@{push}') // '';
		@sources = ($branch) if $branch eq $default || $branch eq branch_now($dir) && $goal eq "$remote/$default";
	}
	for my $spec (@names) {
		$spec =~ s/^\+//;
		my ($from, $to) = split /:/, $spec, 2;
		next if $from eq '' && defined $to;
		$_ = $branch for grep { defined && ($_ eq 'HEAD' || $_ eq '@' || index($_, "\0") >= 0) } $from, $to;
		$to = $from if !defined $to || $to eq '';
		$to =~ s{^refs/heads/}{};
		push @sources, $from if $to eq $default;
	}
	for my $from (@sources) {
		my @tips = ref_for($scope, $dir, $from);
		push @tips, @{ $scope->{"merged $dir"} // [] } if $from eq $default;
		judge($dir, $default, ["refs/remotes/$remote/$default"], \@tips);
	}
}

sub ref_for {
	my ($scope, $dir, $name) = @_;
	(my $branch = $name) =~ s{^refs/heads/}{};
	return "new $branch" if $scope->{"commit $dir $branch"};
	return tip($scope, $dir, $branch) if $branch eq branch_of($scope, $dir);
	return $name;
}

sub gh_command {
	my ($scope, @args) = @_;
	my $dir = $scope->{dir};
	my (@names, @repo);
	while (@args) {
		my $arg = shift @args;
		if ($arg =~ /^(?:-R|--repo)\z/) { @repo = ('--repo', shift(@args) // return) }
		elsif ($arg =~ /^(?:-R|--repo=)(.+)/) { @repo = ('--repo', $1) }
		elsif ($arg =~ /^(?:-b|--body|-F|--body-file|-t|--subject|-A|--author-email|--match-head-commit)\z/) { shift @args }
		elsif ($arg eq '--disable-auto' || $arg eq '--help' || $arg eq '-h') { return }
		elsif ($arg !~ /^-/) { push @names, $arg }
	}
	return if @names < 2 || $names[0] ne 'pr' || $names[1] ne 'merge';
	my $default = ChangeReview::Git::default_branch($dir) // return;
	my ($head, $base) = pull_request($dir, @repo, grep { index($_, "\0") < 0 } @names[2 .. $#names]);
	return if defined $base && $base ne $default && !@repo;
	if (!defined $head) {
		push @found, "gh pr merge brings a change into $default, and its commit could not be read from GitHub to look for a review.";
		return;
	}
	judge($dir, $default, ["refs/remotes/origin/$default"], [$head]);
}

sub pull_request {
	my ($dir, @args) = @_;
	my $out;
	eval {
		local $SIG{ALRM} = sub { die "timeout\n" };
		alarm 10;
		open my $saved, '>&', \*STDERR;
		open STDERR, '>', File::Spec->devnull;
		chdir $dir;
		my $pid = open my $pipe, '-|', 'gh', 'pr', 'view', @args, '--json', 'headRefOid,baseRefName';
		open STDERR, '>&', $saved;
		if ($pid) { local $/; $out = <$pipe>; close $pipe }
		alarm 0;
	};
	my $pr = eval { JSON::PP->new->utf8->decode($out // '') } // {};
	return @$pr{qw(headRefOid baseRefName)};
}

# Adds a question when a commit among @$tips that is not in @$known has no
# passed review. A tip "new BRANCH" is a commit this command is about to make.
sub judge {
	my ($dir, $default, $known, $tips) = @_;
	my @known = grep { defined } map { first_line($dir, 'rev-parse', '--verify', '--quiet', "$_^{commit}") } @$known;

	my (@commits, @open);
	for my $tip (@$tips) {
		if ($tip =~ /^new /) {
			# "git commit ... && git push": the commit does not exist yet, but
			# its files do, and they may be the reviewed ones.
			my $tree = ChangeReview::Git::worktree_tree($dir) // '';
			next if grep { $_->{status} eq 'passed' && $_->{tree} eq $tree } ChangeReview::Git::read_reviews($dir);
			push @found, "this command makes a new commit and brings it into $default without a review.";
			return;
		}
		my $commit = index($tip, "\0") < 0 && $tip !~ /^-/
			? first_line($dir, 'rev-parse', '--verify', '--quiet', "$tip^{commit}") : undef;
		if (!defined $commit) {
			(my $name = $tip) =~ s/\0/.../g;
			push @open, $name;
			next;
		}
		push @commits, $commit;
	}
	my @missing = @commits ? ChangeReview::Git::uncovered($dir, \@commits, \@known) : ();
	if (@missing) {
		my $short = substr $missing[0], 0, 10;
		my $count = @missing == 1 ? "commit $short goes" : @missing . " commits up to $short go";
		my %failed = map { $_->{status} eq 'failed' ? ($_->{head} => 1) : () } ChangeReview::Git::read_reviews($dir);
		my $why = $failed{ $missing[0] } ? 'its last review left serious findings open.' : 'no passed review.';
		push @found, "$count into $default with $why";
	}
	elsif (@open) {
		push @found, "\"$open[0]\" goes into $default, and its commit is not known here, so no review was found.";
	}
}
