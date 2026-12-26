use strict;
use warnings;
use Cwd ();
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Time::HiRes qw(time sleep);
use Sandbox;

# The result of a proof comes from what the script has seen, not from anybody's
# word, and another tool can read it.

my $GOOD = mutant('<= 10', '< 10', 'BROKEN', 'P1 the tenth is refused');
my $BAD = mutant('<= 10', '<= 11', 'BROKEN', 'P2 the eleventh is allowed');

sub begin {
	my ($dir, $asked, @target) = @_;
	my ($out) = proof($dir, $asked, 'begin', @target);
	my ($id) = $out =~ /^Proof: (\w+)$/m;
	return ($id, $out);
}

sub mutate_for {
	my ($dir, $id, $mutants, @command) = @_;
	return run($dir, $mutants, '--proof', $id, '--file', 'limit.pl', '--', @command ? @command : ($^X, 'check.pl'));
}

# The last line of the results: [time, status, base, head, tree, branch, words].
sub last_result {
	my ($dir) = @_;
	my $file = git($dir, 'rev-parse', '--path-format=absolute', '--git-common-dir') . '/evidence-tests/results.tsv';
	my @lines = split /\n/, read_file($file) // '';
	return @lines ? [split /\t/, $lines[-1]] : [];
}

subtest 'every rule proven, or left open by name' => sub {
	my $dir = repo();
	my ($id, $said) = begin($dir, "- The tenth is allowed\n* The eleventh is not\n\n");
	like($said, qr/^P1 The tenth is allowed\nP2 The eleventh is not\n/m, 'what was asked gets numbers');
	my ($out, $code) = proof($dir, '', 'result', $id);
	is($code, 1, 'without a mutant nothing is proven');
	is(last_result($dir)->[1], 'failed', 'and it is recorded so');

	mutate_for($dir, $id, $GOOD . $BAD);
	($out, $code) = proof($dir, '', 'result', $id);
	like($out, qr/^P1 The tenth is allowed: PROVEN, 1 mutant\(s\) killed\nP2 The eleventh is not: OPEN, survived: P2 the eleventh is allowed\nRecorded as failed: 1 of 2 proven, 0 left open by name, 1 open/m, 'a survivor leaves its rule open');
	is(last_result($dir)->[1], 'failed', 'so the proof has not passed');

	($out, $code) = proof($dir, '', 'result', $id, '--open', 'P2: nobody orders eleven');
	is($code, 0, 'a rule left open by name does not hinder it');
	like($out, qr/P2 The eleventh is not: OPEN, .*Left open: nobody orders eleven\nRecorded as passed: 1 of 2 proven, 1 left open by name/, 'and is told');
	my ($time, $status, $base, $head, $tree, $branch, $words) = @{ last_result($dir) };
	is($status, 'passed', 'the result');
	cmp_ok(abs($time - time), '<', 60, 'its time');
	is($base, git($dir, 'rev-parse', 'main'), 'covers the branch from where it left the default branch');
	is($head, git($dir, 'rev-parse', 'HEAD'), 'to the present commit');
	is($tree, git($dir, 'rev-parse', 'HEAD^{tree}'), 'with its files');
	is($branch, 'limit', 'names the branch');
	is($words, '1 proven; open P2 The eleventh is not (nobody orders eleven)', 'and what is open');
	is(git($dir, 'status', '--porcelain'), '', 'nothing is added to the project');
	SKIP: {
		skip 'rights are different here', 1 if $WINDOWS;
		is((stat "$dir/.git/evidence-tests/results.tsv")[2] & 0777, 0666 & ~umask, 'in a file with the usual rights');
	}

	# A better test: the same mutant is killed now.
	write_file("$dir/check.pl", $CHECK =~ s/exit\(.*/exit(allowed(10) && !allowed(11) ? 0 : print "BROKEN");/sr);
	mutate_for($dir, $id, $BAD);
	($out, $code) = proof($dir, '', 'result', $id);
	ok($code == 0 && $out =~ /Recorded as passed: 2 of 2 proven\./, 'a survivor that a test notices later is killed');
	mutate_for($dir, $id, $BAD, 'true');
	is((proof($dir, '', 'result', $id))[1], 0, 'and stays so when another test does not notice it');

	is((proof($dir, '', 'result', $id, '--open', 'P3: no such rule'))[1] ? 1 : 0, 1, 'only a rule on the list can be left open');
	is((proof($dir, '', 'result', $id, '--open', 'P2'))[1] ? 1 : 0, 1, 'and only with a reason');
	($id) = begin($dir, "Only one\n");
	is((proof($dir, '', 'result', $id, '--open', 'P1: later'))[1], 1, 'with every rule left open nothing is proven');
	($id) = begin($dir, '');
	is((proof($dir, '', 'result', $id))[1], 1, 'nor without rules');

	my ($old, $new) = map { (begin($dir, "Only one\n"))[0] } 1, 2;
	utime 1, time - 31 * 86400, "$data/proofs/$old";
	utime 1, time - 29 * 86400, "$data/proofs/$new";
	begin($dir, '');
	is_deeply([map { -e "$data/proofs/$_" ? 1 : 0 } $old, $new], [0, 1], 'what a proof leaves is deleted after 30 days');
};

subtest 'only a kill counts' => sub {
	my $dir = repo();
	my ($id) = begin($dir, "The tenth is allowed\n");
	mutate_for($dir, $id, mutant('<= 10', '< 10', undef, 'P1 no words') . mutant('<= 10', '< 10; }}}', 'BROKEN', 'P1 no build') . mutant('<= 12', '1', undef, 'P1 nowhere'));
	like((proof($dir, '', 'result', $id))[0], qr/^P1 .*: OPEN, no mutant was killed$/m, 'not a failure of unknown reason, a build that fails or a mutant that was not tried');

	mutate_for($dir, $id, $GOOD);
	is((proof($dir, '', 'result', $id))[1], 0, 'a kill does');
	write_file("$dir/limit.pl", "# another version\n$LIMIT");
	my ($out, $code) = proof($dir, '', 'result', $id);
	ok($code == 1 && $out =~ /^P1 .*: OPEN, nothing that counts: limit\.pl has changed since$/m, 'until the code changes');
	mutate_for($dir, $id, $GOOD);
	is((proof($dir, '', 'result', $id))[1], 0, 'and a new one again');
	mutate_for($dir, $id, mutant('<= 10', '<= 11', undef, 'P1 the eleventh is allowed'));
	like((proof($dir, '', 'result', $id))[0], qr/^P1 .*: OPEN, survived: P1 the eleventh is allowed$/m, 'a kill does not hide another mutant that survives');


	($id) = begin($dir, "The tenth is allowed\n");
	mutate_for($dir, $id, $GOOD);
	write_file("$dir/check.pl", 'print "ok 1\n";');
	mutate_for($dir, $id, $GOOD);
	like((proof($dir, '', 'result', $id))[0], qr/^P1 .*: OPEN, survived: P1 the tenth is refused$/m, 'nor a kill of the same command before its test was weakened');
	write_file("$dir/check.pl", $CHECK);
	mutate_for($dir, $id, $GOOD);
	is((proof($dir, '', 'result', $id))[1], 0, 'the last run of a command counts');

	($out, $code) = mutate_for($dir, $id, mutant('<= 10', '< 10', 'BROKEN', 'the tenth is refused'));
	ok($code && $out =~ /does not begin with the number of a rule of this proof \(P1\)/, 'a mutant without its rule is refused');
	for ('P11', 'P1a', 'P1.1x', 'P1.1') {
		($out, $code) = mutate_for($dir, $id, mutant('<= 10', '< 10', 'BROKEN', "$_ the tenth is refused"));
		ok($code, "nor does $_ stand for P1");
	}
	mkdir "$dir/lib";
	write_file("$dir/lib/limit.pl", $LIMIT);
	write_file("$dir/lib/check.pl", $CHECK =~ s/limit\.pl/lib\/limit.pl/r);
	my ($below) = begin($dir, "The tenth is allowed\n");
	run($dir, $GOOD, '--proof', $below, '--file', 'lib/limit.pl', '--', $^X, 'lib/check.pl');
	is((proof($dir, '', 'result', $below))[1], 0, 'a file in a folder is found again');
	($out, $code) = mutate_for($dir, 'nothere', $GOOD);
	ok($code && $out =~ /^There is no proof nothere/, 'and one for an unknown proof');
	is(read_file("$dir/limit.pl"), "# another version\n$LIMIT", 'the file is as it was');
};

subtest 'the list of rules' => sub {
	my $dir = repo();
	my ($id) = begin($dir, "Task 3: the limit\n");
	my ($out, $code) = proof($dir, "P1.1 the tenth is allowed\nP1.2. the eleventh is not\nP2 zero is allowed\nP1.10 none at all\n", 'rules', $id);
	is($code, 0, 'rules are added to what was asked');
	is((proof($dir, "P2 zero is  allowed\n", 'rules', $id))[0], $out, 'the same one twice is one');
	mutate_for($dir, $id, $GOOD =~ s/P1/P1.1/r);
	mutate_for($dir, $id, mutant('<= 10', '< 10', 'BROKEN', 'P1.1: the tenth is refused'));
	($out) = proof($dir, '', 'result', $id);
	like($out, qr/^P1 Task 3: the limit\nP1\.1 the tenth is allowed: PROVEN.*\nP1\.2 the eleventh is not: OPEN.*\nP1\.10 none at all: OPEN.*\nP2 zero is allowed: OPEN.*\nRecorded as failed: 1 of 4 proven/m, 'a task is the heading of its rules');
	is((proof($dir, '', 'result', $id, map { ('--open', "$_: later") } 'P1.2', 'P1.10', 'P2'))[1], 0, 'it passes when each of them is settled');
	for ('P1.1 the tenth is refused', 'P1 another task', 'no number', '1.3 a number of a plan', 'P5.1 below nothing') {
		($out, $code) = proof($dir, "P3 fine\n$_\n", 'rules', $id);
		ok($code && $out =~ /^Nothing was added/, "refused: $_");
	}
	unlike((proof($dir, '', 'rules', $id))[0], qr/fine/, 'nothing of such a list is taken');
	mutate_for($dir, $id, mutant('<= 10', '<= 11', 'BROKEN', 'P1 the eleventh is allowed'));
	like((proof($dir, '', 'result', $id))[0], qr/^P1 Task 3: the limit: OPEN, survived/m, 'a mutant of the task itself counts too');
	write_file("$dir/limit.pl", "# another version\n$LIMIT");
	like((proof($dir, '', 'result', $id))[0], qr/^P1 Task 3: the limit: OPEN, nothing that counts/m, 'also when the code has changed');
};

subtest 'what it covers' => sub {
	my $dir = repo();
	my $base = sub { my ($id) = begin($dir, @_); proof($dir, '', 'result', $id); return last_result($dir)->[2] };
	my ($main, $first) = map { git($dir, 'rev-parse', $_) } 'main', 'limit';
	write_file("$dir/more.md", "x\n");
	git($dir, 'add', '-A');
	git($dir, 'commit', '-q', '-m', 'More');
	my $head = git($dir, 'rev-parse', 'HEAD');
	is($base->(''), $main, 'the branch, when nothing is uncommitted');
	write_file("$dir/new.pl", "1;\n");
	is($base->(''), $head, 'else the uncommitted changes');
	is($base->("The limit\n"), $main, 'but the whole branch for given tasks or rules');
	is($base->('', 'branch'), $main, 'and when it is named');
	is($base->("The limit\n", 'uncommitted'), $head, 'only the uncommitted ones');
	is($base->('', "$first..HEAD"), $first, 'a range');
	my $other = git($dir, 'commit-tree', 'main^{tree}', '-p', 'main', '-m', 'Other');
	is($base->('', "$other..limit"), $other, 'with two points from its first commit');
	is($base->('', "$other...limit"), $main, 'with three from where the two parted');
	is($base->("The limit\n", 'audit'), $head, 'an audit covers no commit');
	$base->('', 'branch');
	unlike(git($dir, 'cat-file', '-p', 'HEAD^{tree}'), qr/new\.pl/, 'a new file is not in the commit');
	like(git($dir, 'cat-file', '-p', last_result($dir)->[4]), qr/new\.pl/, 'but in the files of the result');
	is(git($dir, 'status', '--porcelain'), '?? new.pl', 'and stays unstaged');
	git($dir, 'add', '-A');
	git($dir, 'commit', '-q', '-m', 'New');
	is(git($dir, 'rev-parse', 'HEAD^{tree}'), last_result($dir)->[4], 'a commit of these files has the files of the result');

	write_file("$dir/.gitignore", "input\nsaid\n*.log\n");
	write_file("$dir/kept.log", "1\n");
	git($dir, 'add', '-f', 'kept.log', '.gitignore');
	git($dir, 'commit', '-q', '-m', 'Log');
	$base->('');
	is(git($dir, 'show', last_result($dir)->[4] . ':kept.log'), '1', 'also one that is ignored and kept all the same');
	# An edit in the second of the last git command, which changes no size.
	git($dir, 'config', 'core.trustctime', 'false');
	my $then = int(time) - 100;
	utime $then, $then, "$dir/kept.log";
	git($dir, 'update-index', '-q', '--refresh');
	utime $then, $then, "$dir/.git/index";
	write_file("$dir/kept.log", "2\n");
	utime $then, $then, "$dir/kept.log";
	$base->('');
	is(git($dir, 'show', last_result($dir)->[4] . ':kept.log'), '2', 'nor is an edit missed that has just been made');
	git($dir, 'commit', '-q', '-a', '-m', 'Edit');

	git($dir, 'checkout', '-q', 'main');
	my ($id, $out) = begin($dir, '', 'main..limit');
	ok(!$id && $out =~ /is not the commit that is checked out/, 'a range that is not checked out is refused');
	($id, $out) = begin($dir, '', 'gone..HEAD');
	ok(!$id && $out =~ /^Cannot find both ends of gone\.\.HEAD/, 'or has an end that nobody knows');
	($id, $out) = begin($dir, '', 'src/limit');
	ok(!$id && $out =~ /is none of/, 'so is another word');
	is($base->('', 'branch'), $main, 'the default branch itself has nothing to cover');
	# With a remote that is behind, its own commits are the change.
	git($dir, 'update-ref', 'refs/remotes/origin/main', $main);
	git($dir, 'merge', '-q', '--ff-only', 'limit');
	is($base->('', 'branch'), $main, 'unless its remote lacks them');
	my $local = git($dir, 'rev-parse', 'main');
	git($dir, 'checkout', '-q', '-b', 'next');
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'Next');
	is($base->('', 'branch'), $local, 'of the two the nearer one is where a branch began');
	git($dir, 'update-ref', 'refs/remotes/origin/develop', $first);
	git($dir, 'symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/develop');
	is($base->('', 'branch'), $first, 'the remote says which branch is the default one');
};

subtest 'only where it began' => sub {
	my $dir = repo();
	git($dir, 'branch', 'other');
	git($dir, 'worktree', 'add', '-q', '-b', 'second', "$dir two");
	# A test that notices nothing here, and a good one over there.
	write_file("$dir/check.pl", 'print "ok 1\n";');
	my ($id) = begin($dir, "The tenth is allowed\n");
	my $refused = sub {
		my ($where, $why, $name) = @_;
		my ($out, $code) = mutate_for($where, $id, $GOOD);
		ok($code && $out =~ /^Nothing was changed: the proof began $why/, $name) or diag $out;
	};
	$refused->("$dir two", qr/in .*, and this is .* two\.$/m, 'another worktree does not count');
	git($dir, 'stash', '-q');
	git($dir, 'checkout', '-q', 'other');
	$refused->($dir, qr/on the branch "limit", and now .* is on the branch "other"\.$/m, 'nor does another branch');
	git($dir, 'checkout', '-q', 'limit');
	isnt((proof($dir, '', 'result', $id))[1], 0, 'and nothing of it is proven');

	git($dir, 'checkout', '-q', '--detach');
	($id) = begin($dir, "The tenth is allowed\n");
	mutate_for($dir, $id, $GOOD);
	is((proof($dir, '', 'result', $id))[1], 0, 'without a branch');
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'Another');
	$refused->($dir, qr/at the commit \w{10}, and now .* is at \w{10}\.$/m, 'it is the commit that counts');
	my ($out, $code) = proof($dir, '', 'result', $id);
	ok($code == 3 && $out =~ /^Not recorded: the proof began at the commit/, 'also for the result');
};

subtest 'no more than the tests have seen' => sub {
	my $dir = repo();
	my $count = sub { scalar(() = (read_file("$dir/.git/evidence-tests/results.tsv") // '') =~ /\n/g) };
	my $not = sub {
		my ($id, $why, $name) = @_;
		my $before = $count->();
		my ($out, $code) = proof($dir, '', 'result', $id);
		ok($code == 3 && $out =~ /^Not recorded: $why/m && $count->() == $before, $name) or diag $out;
	};
	my $commit = sub { write_file("$dir/$_[0]", $_[1]); git($dir, 'add', '-A'); git($dir, 'commit', '-q', '-m', "Change $_[0]") };

	for my $target ('audit', 'main..HEAD') {
		my ($id) = begin($dir, "The tenth is allowed\n", $target);
		mutate_for($dir, $id, $GOOD);
		is((proof($dir, '', 'result', $id))[1], 0, "$target: recorded");
		is(last_result($dir)->[4], git($dir, 'rev-parse', 'HEAD^{tree}'), "$target: with its files");
		$commit->('unrelated.pl', "# $target\n");
		$not->($id, qr/the proof began at the commit/, "$target: not with a commit that came later");
		isnt((mutate_for($dir, $id, $GOOD))[1], 0, "$target: whose tests would be for nothing");
	}
	my ($id, $out) = begin($dir, "The limit\n", 'main..HEAD~1');
	ok(!$id && $out =~ /HEAD~1 is not the commit that is checked out/, 'a range that ends earlier is refused');

	write_file("$dir/notes.md", "Not committed\n");
	($id) = begin($dir, "The tenth is allowed\n", 'audit');
	mutate_for($dir, $id, $GOOD);
	is((proof($dir, '', 'result', $id))[1], 0, 'an audit beside uncommitted changes');
	is_deeply([@{ last_result($dir) }[1 .. 4]], ['passed', (git($dir, 'rev-parse', 'HEAD')) x 2, ''], 'does not cover them');

	($id) = begin($dir, "The tenth is allowed\n", 'branch');
	write_file("$dir/new_test.pl", "# a test\n");
	mutate_for($dir, $id, $GOOD);
	SKIP: {
		skip 'rights are different here', 1 if $WINDOWS;
		is_deeply([grep { ((stat)[2] & 0777) != (0777 & ~umask) } glob "'$dir/.git/objects'/??"], [], 'what git stores for a run has the usual rights');
	}
	git($dir, 'add', '-A');
	git($dir, 'commit', '-q', '-m', 'Tests');
	is((proof($dir, '', 'result', $id))[1], 0, 'on a branch the tests can be committed before');
	is(last_result($dir)->[3], git($dir, 'rev-parse', 'HEAD'), 'and are covered');
	$commit->('unrelated.pl', "# later\n");
	$not->($id, qr/changed since the last mutation run of this proof: unrelated\.pl\./, 'a later commit is not');
	mutate_for($dir, $id, $GOOD, 'true');
	$not->($id, qr/changed since the last mutation run of this proof/, 'a run in which no test fails does not help');
	mutate_for($dir, $id, $GOOD);
	is((proof($dir, '', 'result', $id))[1], 0, 'until the tests have run with it');
	write_file("$dir/unrelated.pl", "# not committed\n");
	$not->($id, qr/changed since the last mutation run of this proof: unrelated\.pl\./, 'nor is an edit');
	mutate_for($dir, $id, $GOOD);
	git($dir, 'reset', '-q', '--soft', 'main');
	git($dir, 'commit', '-q', '-a', '-m', 'All in one');
	$not->($id, qr/the proof began at a commit that is not in the branch any more/, 'nor a history that was rewritten');
};

subtest 'while it is recorded' => sub {
	# A git that lets something happen before it reads the files for the n-th time.
	my $dir = repo();
	my ($id) = begin($dir, "The tenth is allowed\n");
	mutate_for($dir, $id, $GOOD);
	chomp(my $git = `sh -c 'command -v git'`);
	mkdir "$top/bin";
	write_file("$top/bin/git", qq{#!/bin/sh\ncase " \$* " in *" add -A "*) echo >>"\$COUNT"; if [ "\$(wc -l <"\$COUNT")" -eq "\$AT" ]; then sh "\$EVENT"; fi;; esac\nexec "$git" "\$@"\n});
	chmod 0755, "$top/bin/git";
	local $ENV{PATH} = "$top/bin:$ENV{PATH}";
	local $ENV{COUNT} = "$top/count";
	local $ENV{EVENT} = "$top/event";
	my $job = "$data/running/" . 'a' x 32;
	my %event = (
		'an edit' => "echo '# edited' >>'$dir/limit.pl'\n",
		'a mutation run' => "mkdir '$job'; echo 'project=$dir' >'$job/run'\n",
	);
	for my $what (sort keys %event) {
		my $met = 0;
		for my $at (1 .. 9) {
			write_file("$top/event", $event{$what} . "echo >'$top/met'\n");
			unlink "$top/count", "$top/met";
			local $ENV{AT} = $at;
			my ($out, $code) = proof($dir, '', 'result', $id);
			last if !-e "$top/met";
			$met++;
			isnt($code, 0, "$what before the files are read for the $at. time: not passed") or diag $out;
			write_file("$dir/limit.pl", $LIMIT);
			unlink "$job/run";
			rmdir $job;
		}
		ok($met, 'it happened');
	}
	is((proof($dir, '', 'result', $id))[1], 0, 'and without all that it has');

	# Somebody else adds a line in the moment before the write.
	write_file("$top/Other.pm", <<'END');
package Other;
BEGIN {
	*CORE::GLOBAL::syswrite = sub {
		my ($out, $text, $length, $at) = @_;
		if ($text =~ /\tpassed\t/) { open my $file, '>>:raw', $ENV{RESULTS} or die; print $file "another line\n"; close $file }
		return CORE::syswrite($out, $text, $length, $at);
	};
}
1;
END
	local $ENV{RESULTS} = "$dir/.git/evidence-tests/results.tsv";
	write_file($ENV{RESULTS}, "an old line\n");
	(my $script = $SCRIPT) =~ s/mutate\.pl\z/proof.pl/;
	system "'$^X' '-I$top' -MOther '$script' --data '$data' result $id >/dev/null 2>&1";
	like(read_file($ENV{RESULTS}), qr/\Aan old line\nanother line\n\d+\tpassed\t.*\n\z/, 'a result is added to those of others');
};

subtest 'when it is not recorded' => sub {
	my $dir = repo();
	my ($id) = begin($dir, "The limit\n");
	write_file("$dir/wait.pl", $CHECK =~ s/exit.*//sr . "sleep 20 if !allowed(10); exit 0;\n");
	my $pid = start($dir, $GOOD, '--file', 'limit.pl', '--', $^X, 'wait.pl');
	ok(wait_for(sub { read_file("$dir/limit.pl") =~ /< 10/ }), 'a mutant is in the file');
	my ($out, $code) = proof($dir, '', 'result', $id);
	ok($code == 3 && $out =~ /^Not recorded: a mutation run on .*limit\.pl is at work/, 'while a run is at work');
	kill 'KILL', $pid;
	waitpid $pid, 0;
	is((proof($dir, '', 'result', $id))[1], 3, 'or has left its mutant');
	my ($job) = map { s{/run\z}{}r } grep { read_file($_) =~ /^path=\Q$dir\E\//m } glob "'$data/running'/*/run";
	for my $one ('run', 'record') {
		rename "$job/$one", "$job/$one.aside" or die;
		is((proof($dir, '', 'result', $id))[1], 3, "also when it has left no $one");
		rename "$job/$one.aside", "$job/$one";
	}
	is_deeply(last_result($dir), [], 'nothing is written');
	run($dir, '', '--recover');
	is((proof($dir, '', 'result', $id))[1], 1, 'after that it is');
	git($dir, 'checkout', '-q', '-b', 'other');
	($out, $code) = proof($dir, '', 'result', $id);
	ok($code == 3 && $out =~ /^Not recorded: the proof began on the branch "limit"/, 'not on another branch');

	for my $empty (0, 1) {
		$dir = project();
		if ($empty) { rmdir "$dir/.git"; git($dir, 'init', '-q') }
		($out, $code) = proof($dir, "The limit\n", 'begin');
		ok($code == 0 && $out =~ /^There is no git repository with a commit here/, $empty ? 'nor without a commit' : 'without git it is said at once');
	}
};

subtest 'two proofs at once in two worktrees' => sub {
	my $one = repo();
	my $two = "$one two";
	git($one, 'worktree', 'add', '-q', '-b', 'second', $two);
	local $ENV{CLAUDE_CODE_SESSION_ID} = 'one session';
	my ($first) = begin($one, "The tenth is allowed\n");
	my ($second) = begin($two, "The tenth is allowed\n");
	isnt($first, $second, 'each has its number');
	for my $dir ($one, $two) { write_file("$dir/wait.pl", $CHECK =~ s/exit.*//sr . "sleep 60 if !allowed(10); exit 0;\n") }
	my $pid = start($one, $GOOD, '--proof', $first, '--file', 'limit.pl', '--', $^X, 'wait.pl');
	ok(wait_for(sub { read_file("$one/limit.pl") =~ /< 10/ }), 'the first is at work');
	# A run that was asked to stop may still take a moment to do it.
	my $still = sub { is(read_file("$one/limit.pl") !~ /< 10/ ? 'ended' : (my @asked = glob "'$data/running'/*/stop") ? 'asked to stop' : 'at work', 'at work', $_[0]) };

	like((mutate_for($two, $second, $GOOD))[0], qr/^1 KILLED/m, 'the second is not refused');
	my ($out) = run($two, '', '--recover', '--stop', '--wait', 0.2);
	$still->('what the second stops in its folder');
	like($out, qr/at work in another folder, on .*limit\.pl\. It has nothing to do with this one: leave it alone\./, 'it hears that the other is none of its business');
	run($one, '', '--recover', '--stop', '--proof', $second, '--wait', 0.2);
	$still->('or stops by its number, from any folder');
	is((proof($two, '', 'result', $second))[1], 0, 'the second has its result');
	is((git($two, 'status', '--porcelain')), '?? wait.pl', 'and its folder is as it was');

	my $history = "$top/history of an agent.jsonl";
	require JSON::PP;
	my $cwd = $one;
	utf8::decode($cwd);
	my $end = sub {
		write_file($history, "Proof: $_[0] ... mutate.pl --file limit.pl");
		run($top, JSON::PP->new->utf8->encode({ agent_transcript_path => $history, cwd => $cwd }), '--recover', '--stop', '--hook', 'SubagentStop', '--wait', $_[1]);
	};
	$end->($second, 0.2);
	$still->('the end of the second agent does not stop the first, even when both began in one folder');
	$cwd = $two;
	utf8::decode($cwd);
	$end->($first, 5);
	is(read_file("$one/limit.pl"), $LIMIT, 'the end of its own does, wherever it began');
	waitpid $pid, 0;
	$pid = start($one, $GOOD, '--proof', $first, '--file', 'limit.pl', '--', $^X, 'wait.pl');
	wait_for(sub { read_file("$one/limit.pl") =~ /< 10/ });
	run($two, '', '--recover', '--stop', '--proof', $first);
	is(read_file("$one/limit.pl"), $LIMIT, 'so does its number, from any folder');
	waitpid $pid, 0;

	# Both at work. Whichever the hook finds first, it knows whose agent has ended.
	for my $case ([$one, $first, $two, $second], [$two, $second, $one, $first]) {
		my ($mine, $id, $other, $its) = @$case;
		my %pid = map { $_->[0] => start($_->[0], $GOOD, '--proof', $_->[1], '--file', 'limit.pl', '--', $^X, 'wait.pl') } [$mine, $id], [$other, $its];
		ok(wait_for(sub { !grep { read_file("$_/limit.pl") !~ /< 10/ } $one, $two }), 'two are at work');
		$end->($id, 5);
		is(read_file("$mine/limit.pl"), $LIMIT, 'the end of an agent ends its run');
		ok(read_file("$other/limit.pl") =~ /< 10/ && !(my @asked = glob "'$data/running'/*/stop"), 'and not the other one');
		run($top, '', '--recover', '--stop', 'all');
		waitpid $_, 0 for values %pid;
	}

	is((mutate_for($one, $first, $GOOD))[1], 0);
	is((proof($two, '', 'result', $first))[1], 0, 'the first has its result, asked for from the other folder');
	my @lines = map { [split /\t/] } split /\n/, read_file("$one/.git/evidence-tests/results.tsv");
	is_deeply([map { "@$_[1, 5]" } @lines], ['passed second', 'passed limit'], 'both are kept in the one repository');
};

subtest 'the commands that the skills name' => sub {
	# They are run as they stand there, with the folders of this test.
	my %text = map { $_ => read_file("$FindBin::Bin/../skills/$_/SKILL.md") } 'prove', 'method';
	my %said;
	for my $skill (sort keys %text) {
		push @{ $said{ $2 } }, [$skill, $1] while $text{$skill} =~ /(perl "\$\{CLAUDE_PLUGIN_ROOT\}\/scripts\/\S+ --data "\$\{CLAUDE_PLUGIN_DATA\}" (--recover|begin|rules|result|--file)[^\n`)]*?(?: <<'(\w+)'\n.*?^\3$|(?=[\n`)])))/msg;
	}
	my @allowed = $text{prove} =~ /^allowed-tools: (.*)/m ? $1 =~ /Bash\((.*?)\*\)/g : ();
	my $dir = repo();
	my $id = '';
	my $sh = sub {
		my ($command) = @_;
		(my $root = $SCRIPT) =~ s{/scripts/mutate\.pl\z}{};
		$command =~ s/\$\{CLAUDE_PLUGIN_ROOT\}/$root/g;
		$command =~ s/\$\{CLAUDE_PLUGIN_DATA\}/$data/g;
		$command =~ s/TARGET/branch/;
		$command =~ s/\bID\b/$id/;
		write_file("$dir/input", "$command\n");
		my $out = `cd '$dir' && sh input 2>&1`;
		return ($out, $? >> 8);
	};
	for my $step (['begin', 0, qr/^P2 A refund/m], ['rules', 0, qr/^P1\.2 One more is refused/m], ['--recover', 0, qr/^There is nothing to restore/], ['result', 1, qr/^Recorded as failed: 0 of 3 proven/m]) {
		my ($name, $exit, $expected) = @$step;
		my @commands = @{ $said{$name} || [] };
		ok(scalar @commands, "$name is named");
		for (@commands) {
			my ($skill, $command) = @$_;
			my ($out, $code) = $sh->($command);
			$id = $1 if $out =~ /^Proof: (\w+)/m;
			ok($code == $exit && $out =~ $expected, "$skill: $name works as it is written") or diag $out;
			ok((grep { index($command, $_) == 0 } @allowed), "$skill: and needs no question") if $skill eq 'prove';
		}
	}
};

done_testing;
