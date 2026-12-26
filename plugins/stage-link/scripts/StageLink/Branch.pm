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
	return { dir => $dir, top => $top, common => $common, branch => $branch, default => $default // $branch,
		worktree => ($common ne "$top/.git" ? 1 : 0) };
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

# When a branch was made and from which commit, from its reflog.
sub birth {
	my ($repo, $branch) = @_;
	open my $in, '<', "$repo->{common}/logs/refs/heads/$branch" or return (0, '');
	my $first = <$in> // '';
	return $first =~ /^\w+ (\w+) .*> (\d+) [+-]\d+\t/ ? ($2, $1) : (0, '');
}

# Where $branch at commit $tip stands, against commit $base of the default
# branch: { small, done => {stage => what shows it}, left => {stage => reason}, plan, proof }
sub look {
	my ($repo, $branch, $tip, $base) = @_;
	my $dir = $repo->{dir};
	my $fork = git($dir, 'merge-base', $base, $tip) // $base;
	my (@order, %parents, %tree);
	for (git($dir, 'log', '--no-show-signature', '--topo-order', '--format=%H %T %P', "$fork..$tip")) {
		my ($commit, $tree, @from) = split ' ';
		push @order, $commit;
		($tree{$commit}, $parents{$commit}) = ($tree, \@from);
	}
	my ($lines, @files) = (0);
	for (git($dir, 'diff', '--numstat', '--no-renames', $fork, $tip)) {
		my ($added, $removed, $file) = split /\t/;
		push @files, $file;
		$lines += $_ eq '-' ? $StageLink::Stages::SMALL{lines} + 1 : $_ for $added, $removed;
	}
	my %look = (small => @order && $lines <= $StageLink::Stages::SMALL{lines} && @files <= $StageLink::Stages::SMALL{files},
		commits => scalar @order, done => {}, begun => {}, left => {});
	my $done = $look{done};

	my ($born, $from) = birth($repo, $branch);
	my %own = map { $_ => 1 } @order;
	for my $note (notes($repo)) {
		next if !($own{ $note->{commit} } || $note->{branch} eq $branch && $note->{time} >= $born
			|| $note->{branch} eq $repo->{default} && $note->{commit} ne '' && $note->{commit} eq $from);
		$look{begun}{ $note->{stage} } = $note if $note->{what} eq 'begun';
		$look{left}{ $note->{stage} } = $note->{text} if $note->{what} eq 'left out';
	}
	# Not "is in the default branch": that holds for a new branch too.
	$done->{merge} = "in $repo->{default}" if !@order && grep { $_->{what} eq 'merge' && $_->{commit} eq $tip } notes($repo);

	my %tasks;
	my @texts = grep { /\.md\z/i } @files;
	if (@texts) {
		for (git($dir, 'grep', '-n', '-I', '-E', "$StageLink::Stages::PLAN|^\\*\\*(Spec|Proof):\\*\\*|^### Task [0-9]", $tip, '--', @texts)) {
			my ($file, $text) = /^\w+:(.+?):\d+:(.*)/ or next;
			if ($text =~ /$StageLink::Stages::PLAN/) { $done->{plan} //= $file }
			elsif ($text =~ /^\*\*Spec:\*\*\s*\W*([\w.\/ -]+\.\w+)/) { $done->{design} //= $1 }
			elsif ($text =~ /^### Task/) { $tasks{$file}++ }
			elsif (index($text, $StageLink::Stages::MARK) == 0) { $look{marked}++ }
		}
	}
	my ($design) = grep { m{(?:^|/)specs?(?:/|\.\w+\z)|design\.\w+\z}i } @texts;
	$done->{design} = $design if defined $design;
	my %words = map { $_ => 1 } grep { defined } @$done{qw(design plan)};
	$done->{build} = @order . ' commit(s)' if grep { !$words{$_} } @files;
	if ($branch eq $repo->{branch}) {
		(@look{qw(ledger unfinished)}) = ledger($repo, $done->{plan} && $tasks{ $done->{plan} });
		# Tasks are left: the build goes on, whatever it has committed.
		if ($look{unfinished}) { delete $done->{build}; $look{begun}{build} //= {} }
	}
	for my $stage (grep { $_->{record} && @order } @StageLink::Stages::LIST) {
		my ($file, $which) = @{ $stage->{record} };
		my $open = open_commits("$repo->{common}/$file", \@order, \%parents, \%tree);
		$done->{ $stage->{id} } = 'passed' if $which eq 'every' ? !$open : $open < grep { @{ $parents{$_} } < 2 } @order;
	}
	return \%look;
}

# How many commits no passed result covers. A result covers the commit it names
# or one with the same files, and what lies between it and its own base. Merge
# commits are left out. (The rule of change-review, for its file of results.)
sub open_commits {
	my ($file, $order, $parents, $tree) = @_;
	my %last;
	if (open my $in, '<', $file) {
		while (my $line = <$in>) {
			$line =~ s/\s+\z//;
			my (undef, $status, $base, $head, $files) = split /\t/, $line;
			$last{"$head $files"} = [$status, $base, $head, $files] if defined $files;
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
	return scalar grep { !$covered{$_} && @{ $parents->{$_} } < 2 } @$order;
}

# The stages of one branch that it still needs, in order: [stage, state], where
# state is open, begun, left out or not available.
sub open_stages {
	my ($look, $on) = @_;
	my @open;
	my $later = 0;
	for my $stage (reverse @StageLink::Stages::LIST) {
		my ($id, $needed) = @$stage{qw(id needed)};
		my $begun = $look->{begun}{$id};
		my $state = $look->{done}{$id} ? '' : exists $look->{left}{$id} ? 'left out'
			: $needed eq 'milestone' || $needed eq 'large' && $look->{small} || $needed eq 'marked' && !$look->{marked} ? ''
			: !$on->{ $stage->{plugin} } ? 'not available'
			# A design in the conversation leaves no file: what came after it shows that it ended.
			: $begun && $later && $needed eq 'large' ? '' : $begun ? 'begun' : 'open';
		$later ||= $begun || $look->{done}{$id} && $id ne 'merge';
		unshift @open, [$stage, $state] if $state;
	}
	return @open;
}

# The stages that a merge would miss. One that was begun is taken as done when
# its plugin keeps no result for every commit.
sub missing {
	my ($look, $on) = @_;
	return map { $_->[0] } grep {
		my ($stage, $state) = @$_;
		$stage->{id} ne 'merge' && ($state eq 'open' || $state eq 'begun' && ($stage->{record} || ['', ''])->[1] eq 'every');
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
		$next //= $stage if ($state{$id} // '') =~ /^(?:open|begun)\z/;
	}
	return $next;
}

# One line about a branch for Claude.
sub describe {
	my ($repo, $branch, $look, $on) = @_;
	my @open = open_stages($look, $on);
	my %open = map { $_->[0]{id} => $_->[1] } @open;
	my @done = map { my $id = $_->{id}; $look->{done}{$id} ? "$id ($look->{done}{$id})" : $look->{begun}{$id} && !$open{$id} ? $id : () } @StageLink::Stages::LIST;
	my %by;
	push @{ $by{ $_->[1] } }, $_->[1] eq 'left out' ? "$_->[0]{id} ($look->{left}{$_->[0]{id}})" : $_->[1] eq 'not available' ? "$_->[0]{id} ($_->[0]{plugin} is not on here)" : $_->[0]{id} for @open;
	return "Branch $branch" . ($look->{small} && $look->{commits} ? ', a small change' : '') . ': '
		. join('; ', @done ? 'done: ' . join(', ', @done) : (), $look->{ledger} ? $look->{ledger} : (), map { $by{$_} ? "$_: " . join(', ', @{ $by{$_} }) : () } 'left out', 'begun', 'open', 'not available') . '.';
}

# The ledgers of Superpowers in a working tree.
sub ledgers { my ($top) = @_; $top =~ s/([\\ \[\]{}*?~'"])/\\$1/g; return glob "$top/.superpowers/sdd/*/progress.md" }

# How far the ledgers are, in words, and whether tasks are left.
sub ledger {
	my ($repo, $tasks) = @_;
	my (@said, $left);
	for my $file (ledgers($repo->{top})) {
		open my $in, '<', $file or next;
		my %done = map { /^\W*Task (\d+): complete/ ? ($1 => 1) : () } <$in>;
		push @said, "ledger $file: " . (%done ? 'tasks complete: ' . join ' ', sort { $a <=> $b } keys %done : 'no task complete') . ($tasks ? " of $tasks" : '');
		$left = 1 if keys %done < ($tasks // 1e9);
	}
	return (join('; ', @said), $left);
}

1;
