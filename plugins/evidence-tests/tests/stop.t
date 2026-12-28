use strict;
use warnings;
use Cwd ();
use File::Path qw(make_path);
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Time::HiRes qw(time sleep);
use Sandbox;

# However a run ends, the file is what it was before.

subtest 'a command that hangs' => sub {
	my $dir = project();
	# The child of a child writes a file if it outlives the limit.
	if ($WINDOWS) {
		write_file("$dir/outer.cmd", "\@cmd /c .\\inner.cmd\r\n\@rem\r\n");
		write_file("$dir/inner.cmd", "\@ping -n 11 127.0.0.1 >nul\r\n\@echo late >late\r\n");
	}
	my $late = $WINDOWS ? 'cmd /c ".\outer.cmd"' : "'$^X' -e 'sleep 10'; echo late >late";
	write_file("$dir/slow.sh", "grep -q '<= 10' limit.pl && exit 0\necho started\n($late) &\nwait\n");
	my $start = time;
	{
		local $ENV{MSYS2_ARG_CONV_EXCL} = '*';
		my ($out, $code) = mutate($dir, mutant('<= 10', '< 10', 'started'), '--seconds', 6, '--', 'sh slow.sh');
		is($code, 0, 'the run ends');
		like($out, qr/TIMEOUT after 6 s, so it is not killed\n  \| started/, 'a hang is no kill');
	}
	cmp_ok(time - $start, '<', 25, 'without waiting for the command');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
	sleep 7;
	ok(!-e "$dir/late", 'and nothing of the command is left running');
};

# Starts a run whose tests hang on the mutant, and waits until it is there.
sub hanging {
	my ($dir, $seconds) = @_;
	$seconds //= 20;
	write_file("$dir/wait.pl", "$CHECK" =~ s/exit.*//sr . "sleep $seconds if !allowed(10); exit 0;\n");
	my $pid = start($dir, mutant('<= 10', '< 10'), '--file', 'limit.pl', '--', $^X, 'wait.pl');
	ok(wait_for(sub { read_file("$dir/limit.pl") =~ /< 10/ }), 'the mutant is in the file');
	sleep 0.3;
	return $pid;
}

subtest 'stopped by a signal' => sub {
	for my $signal ('TERM', 'INT', 'HUP') {
		my $dir = project();
		my $pid = hanging($dir);
		kill $signal, $pid;
		waitpid $pid, 0;
		is($? >> 8, 130, "$signal: the run ends");
		is(read_file("$dir/limit.pl"), $LIMIT, "$signal: the file is as it was");
		like(read_file("$dir/said"), qr/^Stopped by SIG$signal\. limit\.pl is as it was/m, "$signal: it says so");
	}
	is_deeply([leftovers()], [], 'no copies stay behind');
};

subtest 'killed at once' => sub {
	my $dir = project();
	# Long enough for the six scripts below, also on a busy computer.
	my $pid = hanging($dir, 60);
	my ($busy, $code) = mutate($dir, mutant('< 10', '> 10'));
	isnt($code, 0, 'a second run in the same project is refused');
	like($busy, qr/^Another mutation run is at work/, 'with the reason');
	my ($told) = run($dir, '', '--recover');
	like($told, qr/^A mutation run is still at work on/, 'a run that is at work is left alone');
	like($told, qr/--data ".*plugin data" --recover --stop all/, 'and how to end it, with the folder of this plugin');
	like((run($_, '', '--recover', '--hook', 'SessionStart'))[0], qr/still at work on/, 'a session that starts in this project hears of it') for $dir, other_name($dir);
	is((run(project(), '', '--recover', '--hook', 'SessionStart'))[0], '', 'one in another project does not');
	like(read_file("$dir/limit.pl"), qr/< 10/, 'with its mutant');

	kill 'KILL', $pid;
	waitpid $pid, 0;
	like(read_file("$dir/limit.pl"), qr/< 10/, 'the mutant stays in the file');
	my ($out) = run($top, '', '--recover', '--hook', 'SessionStart');
	require JSON::PP;
	my $said = JSON::PP->new->utf8->decode($out);
	like($said->{systemMessage}, qr/Restored .*my shop \x{436}\x{e9} .*limit\.pl, which an interrupted/, 'the hook tells the user');
	like($said->{systemMessage}, qr/^Mutation run: /, 'as the script, which more than one plugin has');
	like($said->{systemMessage}, qr/\nData folder: .*plugin data$/, 'with the folder that says whose run it was');
	unlike($said->{systemMessage}, qr/evidence-tests:/, 'not as one plugin');
	is($said->{hookSpecificOutput}{additionalContext}, $said->{systemMessage}, 'and Claude');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
	is((run($top, '', '--recover', '--hook', 'SessionStart'))[0], '', 'then the hook is silent');

	$pid = hanging($dir);
	kill 'KILL', $pid;
	waitpid $pid, 0;
	($out, $code) = mutate($dir, mutant('<= 10', '< 10', 'BROKEN'));
	like($out, qr/^Restored .*\n.*green.*\n(?:.*\n)+.*KILLED/, 'the next run puts the file back first');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
};

subtest 'a reader that leaves early' => sub {
	my $dir = project();
	write_file("$dir/input", join '', map { mutant('<= 10', "<= 1$_") } 1 .. 3);
	system 'sh', '-c', 'cd "$1" && "$2" "$3" --data "$4" --file limit.pl -- "$2" check.pl <"$5" | head -1 >/dev/null; sleep 1',
		'sh', $dir, $^X, $SCRIPT, $data, "$dir/input";
	like((run($dir, '', '--recover'))[0], qr/^There is nothing to restore/, 'the run ends');
	is_deeply([leftovers()], [], 'without leftovers');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
};

subtest 'stopped by a request' => sub {
	# A shell that Claude Code ends takes its programs with it on Unix. On Windows
	# they often go on, so a run also has to hear that nobody needs it.
	my $history = "$top/agent history.jsonl";
	require JSON::PP;
	local $ENV{CLAUDE_CODE_SESSION_ID} = 'one';
	my $dir = project();
	my $from = sub {
		my $cwd = $_[0];
		# Claude Code gives it as Windows writes it.
		chomp($cwd = `cygpath -w '$cwd'`) if $WINDOWS;
		utf8::decode($cwd);
		return JSON::PP->new->utf8->encode({ agent_transcript_path => $history, cwd => $cwd });
	};
	my $input = $from->($dir);
	my $pid = hanging($dir, 60);
	# A run that was asked to stop may still take a moment to do it.
	my $still = sub { is(read_file("$dir/limit.pl") !~ /< 10/ ? 'ended' : (my @asked = glob "'$data/running'/*/stop") ? 'asked to stop' : 'at work', 'at work', $_[0]) };
	my ($out) = run($dir, '', '--recover');
	like($out, qr/^A mutation run is still at work on .*limit\.pl\./, 'without --stop it is only named');
	run($top, '', '--recover', '--stop', '--wait', 0.2);
	$still->('from another folder --stop does not stop it: there it belongs to somebody else');
	{
		local $ENV{CLAUDE_CODE_SESSION_ID} = 'two';
		run($dir, '', '--recover', '--stop', '--wait', 0.2);
		$still->('another session does not stop it');
	}
	write_file($history, 'perl mutate.pl --file other.pl');
	is((run($top, $input, '--recover', '--stop', '--hook', 'SubagentStop', '--wait', 0.2))[0], '', 'the end of an agent that works on something else');
	$still->('does not stop it either');
	write_file($history, 'perl mutate.pl --file limit.pl');
	# Another worktree is a project of its own, also when it lies in this one.
	make_path("$dir/worktrees/two");
	write_file("$dir/worktrees/two/.git", 'gitdir: elsewhere');
	run($top, $from->($_), '--recover', '--stop', '--hook', 'SubagentStop', '--wait', 0.2) for project(), "$dir/worktrees/two";
	$still->('nor does an agent that has a file of the same name in another worktree');
	run($top, '{}', '--recover', '--stop', '--hook', 'SubagentStop', '--wait', 0.2);
	$still->('nor one of which nothing is known');
	{
		local $ENV{CLAUDE_CODE_SESSION_ID};
		delete $ENV{CLAUDE_CODE_SESSION_ID};
		run($top, $input, '--recover', '--stop', '--hook', $_, '--wait', 0.2) for 'Interrupt', 'SubagentStop', 'SessionEnd';
		$still->('a hook that does not know its session stops nothing');
	}
	mkdir "$dir/lib";
	$input = $from->("$dir/lib");
	($out) = run($top, $input, '--recover', '--stop', '--hook', 'SubagentStop');
	my $said = JSON::PP->new->utf8->decode($out);
	like($said->{systemMessage}, qr/Stopped the mutation run on .*limit\.pl, for which nobody waited/, 'the end of its own agent does, and the user is told');
	ok(!$said->{hookSpecificOutput}, 'without words to the agent, which would set it to work again');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
	waitpid $pid, 0;
	is($? >> 8, 130, 'the run has ended itself');
	is_deeply([leftovers()], [], 'without leftovers');

	for my $how (['--hook', 'Interrupt'], ['--hook', 'SessionEnd'], []) {
		$dir = project();
		$pid = hanging($dir);
		run(@$how ? $top : $dir, '{}', '--recover', '--stop', @$how);
		is(read_file("$dir/limit.pl"), $LIMIT, "@$how: stopped, the file is as it was");
		waitpid $pid, 0;
	}
	$dir = project();
	$pid = hanging($dir);
	local $ENV{CLAUDE_CODE_SESSION_ID} = 'two';
	run($top, '', '--recover', '--stop', 'all');
	is(read_file("$dir/limit.pl"), $LIMIT, '--stop all does not ask whose it is');
	waitpid $pid, 0;

	delete $ENV{CLAUDE_CODE_SESSION_ID};
	$dir = project();
	$pid = hanging($dir);
	run($dir, '', '--recover', '--stop');
	is(read_file("$dir/limit.pl"), $LIMIT, 'nor does --stop by hand, outside of any session');
	waitpid $pid, 0;

	# Without git the project is the folder of the call.
	require $SCRIPT;
	$dir = main::real(project());
	rmdir "$dir/.git";
	mkdir "$dir/lib";
	ok(main::works_in($dir, $dir) && main::works_in($dir, "$dir/lib"), 'without git an agent works in its folder and below');
	ok(!main::works_in("$dir/lib", $dir) && !main::works_in($dir, "$dir two"), 'and nowhere else');
};

# A session often stays in the main folder while its agent works in a worktree.
subtest 'an agent in another worktree' => sub {
	require JSON::PP;
	local $ENV{CLAUDE_CODE_SESSION_ID} = 'one';
	my $main = project();
	my $tree = project();
	rmdir "$tree/.git";
	write_file("$tree/.git", 'gitdir: elsewhere');
	mkdir "$tree/lib";
	my $history = "$top/worktree history.jsonl";
	my $json = JSON::PP->new->utf8->canonical;
	my $says = sub {
		my ($folder) = @_;
		utf8::decode($folder);
		write_file($history, $json->encode({ input => { command => "cd \"$folder\" && perl mutate.pl --file limit.pl" } }) . "\n");
	};
	my $call = sub {
		my $cwd = $main;
		chomp($cwd = `cygpath -w '$cwd'`) if $WINDOWS;
		utf8::decode($cwd);
		run($main, $json->encode({ agent_transcript_path => $history, cwd => $cwd }), '--recover', '--stop', '--hook', 'SubagentStop', '--wait', @_);
	};
	my $pid = hanging($tree, 60);
	for my $other ("$tree-2", "$tree copy", "$tree.old", $main) {
		$says->($other);
		$call->(0.2);
		my @asked = glob "'$data/running'/*/stop";
		ok(!@asked && read_file("$tree/limit.pl") =~ /< 10/, 'a run goes on when the history names only ' . ($other =~ s{.*/}{}r));
	}
	$says->($tree);
	$call->(10);
	is(read_file("$tree/limit.pl"), $LIMIT, 'one in a worktree that the history names is ended, and the file is back');
	waitpid $pid, 0;
	is($? >> 8, 130, 'the run has ended itself');

	require $SCRIPT;
	my $project = main::real($tree);
	my %way = ('as it is here' => $project);
	if ($WINDOWS) {
		chomp($way{'with / and a drive'} = `cygpath -m '$tree'`);
		chomp($way{'with \\ and a drive'} = `cygpath -w '$tree'`);
		$way{'as Git Bash writes a drive'} = $way{'with / and a drive'} =~ s{^(\w):}{/\l$1}r;
	}
	my $named = sub {
		my ($command) = @_;
		utf8::decode($command);
		return main::names_folder($json->encode({ command => $command }), $project);
	};
	for my $how (sort keys %way) {
		my $way = $way{$how};
		ok($named->($_), "$how: " . s/\n/ and a new line/r) for "cd \"$way\" && ls", "cd '$way' && ls", "cd $way && ls", "cd $way; ls", "Folder: $way\n", "Work in $way.", "cat \"$way/lib/a.pl\"", $way;
		ok($named->("cat \"$way\\lib\\a.pl\""), "$how: a file inside, with \\") if $WINDOWS;
		ok(!$named->($_), "$how, not: $_") for "cd \"$way-2\"", "cd '$way 2'", "cd \"$way copy\"", "cd $way.old", "cd ${way}0", "cd $way/../other";
	}
	# A worktree that lies inside is a project of its own.
	make_path("$tree/worktrees/two");
	write_file("$tree/worktrees/two/.git", 'gitdir: elsewhere');
	ok(!$named->("cd \"$project/worktrees/two\" && ls"), 'a worktree inside the project is not the project');
	ok(!$named->("cat $project/worktrees/two/lib/a.pl"), 'nor is a file in it');
	ok($named->("ls $project/worktrees"), 'the folder that holds it is');
	ok(!main::names_folder('{"command":"ls /"}', ''), 'a run without a project is named by nobody');
};

subtest 'the hooks' => sub {
	require JSON::PP;
	my $hooks = JSON::PP->new->utf8->decode(read_file("$FindBin::Bin/../hooks/hooks.json"))->{hooks};
	is_deeply([sort keys %$hooks], [qw(Interrupt SessionEnd SessionStart Stop SubagentStop)], 'every way in which work ends has one');
	(my $root = $SCRIPT) =~ s{/scripts/mutate\.pl\z}{};
	for my $event (sort keys %$hooks) {
		my $dir = project();
		my $pid = hanging($dir);
		kill 'KILL', $pid;
		waitpid $pid, 0;
		(my $command = $hooks->{$event}[0]{hooks}[0]{command}) =~ s/\$\{CLAUDE_PLUGIN_ROOT\}/$root/;
		$command =~ s/\$\{CLAUDE_PLUGIN_DATA\}/$data/;
		my $out = `echo '{}' | $command 2>&1`;
		like($out, qr/Restored/, "$event: tells of it");
		is(read_file("$dir/limit.pl"), $LIMIT, "$event: puts the file back");
	}
};

subtest 'the caller is gone' => sub {
	my $dir = project();
	write_file("$dir/wait.pl", $CHECK =~ s/exit.*//sr . "sleep 20 if !allowed(10); exit 0;\n");
	write_file("$dir/input", mutant('<= 10', '< 10'));
	my $pid = fork // die;
	if (!$pid) {
		chdir $dir;
		exec 'sh', '-c', '"$1" "$2" --data "$3" --file limit.pl -- "$1" wait.pl <input >said 2>&1; true', 'sh', $^X, $SCRIPT, $data;
	}
	ok(wait_for(sub { read_file("$dir/limit.pl") =~ /< 10/ }), 'the mutant is in the file');
	kill 'KILL', $pid;
	waitpid $pid, 0;
	ok(wait_for(sub { read_file("$dir/limit.pl") eq $LIMIT }), 'the run puts the file back');
};

subtest 'an error in the middle' => sub {
	my $dir = project();
	mkdir "$dir/tmp";
	local $ENV{TMPDIR} = "$dir/tmp";
	write_file("$dir/check.pl", "rmdir 'tmp'; exit 0;");
	# File::Temp takes this folder and not another only if it is there.
	my ($out, $code) = mutate($dir, mutant('<= 10', '< 10'), '--build', "grep -q '<= 10' limit.pl || exit 0", '--', "'$^X' check.pl; mkdir tmp 2>/dev/null; rm -rf tmp");
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
	like($out, qr/^Stopped: .*\n(?:.*\n)*limit\.pl is byte for byte as it was/m, 'and the error is told');
	is($code, 1, 'as an error');
	is_deeply([leftovers()], [], 'without leftovers');
};

done_testing;
