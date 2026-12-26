use strict;
use warnings;
use FindBin ();
use Cwd ();
use Fcntl qw(:flock);
use File::Path qw(make_path);
use File::Temp ();
use POSIX ();
use Test::More;
use Time::HiRes qw(time sleep);

# Whatever happens to a mutation run, the file is what it was before, and only
# a failure for the right reason counts.

my $WINDOWS = $^O =~ /cygwin|msys/;
my $script = Cwd::abs_path("$FindBin::Bin/../scripts/mutate.pl");
my $tmp = File::Temp->newdir;
my $top = Cwd::abs_path("$tmp");
my $data = "$top/plugin data";
my $LIMIT = "sub allowed {\n\tmy (\$count) = \@_;\n\treturn \$count <= 10;\n}\n1;\n";
my $CHECK = "require './limit.pl';\nprint \"accepts the tenth: \", (allowed(10) ? 'yes' : 'BROKEN'), \"\\n\";\nexit(allowed(10) ? 0 : 1);\n";
my $number = 0;

sub write_file {
	my ($path, $text) = @_;
	open my $out, '>:raw', $path or die "$path: $!";
	print {$out} $text;
	close $out;
}

sub read_file {
	open my $in, '<:raw', $_[0] or return undef;
	local $/;
	return <$in> // '';
}

# A project whose folder has a space and letters of another script.
sub project {
	my ($text) = @_;
	my $dir = "$top/my shop \xd0\xb6\xc3\xa9 " . ++$number;
	make_path("$dir/.git");
	write_file("$dir/limit.pl", $text // $LIMIT);
	write_file("$dir/check.pl", $CHECK);
	return $dir;
}

sub mutant {
	my ($old, $new, $words, $name) = @_;
	return '<<<<<<< ' . ($name // 'a wrong limit') . "\n$old\n=======\n$new\n>>>>>>> " . ($words // '') . "\n";
}

sub start {
	my ($dir, $input, @args) = @_;
	write_file("$top/input", $input);
	my $pid = fork // die;
	return $pid if $pid;
	chdir $dir;
	open STDIN, '<', "$top/input";
	open STDOUT, '>', "$dir/said";
	open STDERR, '>&', \*STDOUT;
	exec $^X, $script, '--data', $data, @args;
}

sub run {
	my ($dir, @more) = @_;
	waitpid start($dir, @more), 0;
	return (read_file("$dir/said"), $? >> 8);
}

sub mutate {
	my ($dir, $input, @args) = @_;
	return run($dir, $input, '--file', 'limit.pl', @args ? @args : ('--', $^X, 'check.pl'));
}

sub wait_for {
	my ($true) = @_;
	for (1 .. 300) { return 1 if $true->(); sleep 0.05 }
	return 0;
}

sub leftovers { return grep { !m{/lock\z} } glob "'$data/running'/*/*" }

subtest 'verdicts' => sub {
	my $dir = project();
	my ($out, $code) = mutate($dir,
		mutant('<= 10', '< 10', 'accepts the tenth: BROKEN', 'killed')
		. mutant('<= 10', '<= 11', 'accepts the tenth: BROKEN', 'survived')
		. mutant('<= 10', '< 10', undef, 'no words')
		. mutant('<= 10', '< 10', 'something else', 'other words')
		. mutant('<= 10;', '<= 10; }}}', 'accepts', 'broken text')
		. mutant('return', 'die "SyntaxError"; return', 'SyntaxError', 'not built')
		. mutant('<= 12', '< 12', undef, 'nowhere')
		. mutant('count', 'amount', undef, 'twice')
		. mutant('<= 10', '<= 10', undef, 'same')
		. mutant("\n\treturn \$count <= 10;", "\n\treturn;", undef, "two lines"));
	is($code, 0, 'the run ends well');
	like($out, qr/^Without a mutant: green.*\n  \| accepts the tenth: yes\n/m, 'the tests ran without a mutant first');
	like($out, qr/^killed \(line 3\): KILLED in .*\n  \| accepts the tenth: BROKEN\n/m, 'killed, with the line and the reason');
	like($out, qr/^survived \(line 3\): SURVIVED/m, 'survived');
	like($out, qr/^no words \(line 3\): FAILED.*only if the reason/m, 'a failure without expected words is not yet killed');
	like($out, qr/^other words \(line 3\): FAILED.*nowhere is "something else"/m, 'nor is one with other words');
	like($out, qr/^broken text \(line 3\): NO BUILD/m, 'nor code that does not parse');
	like($out, qr/^not built \(line 3\): NO BUILD/m, 'what looks like a failed build is no kill, even with the expected words');
	like($out, qr/^nowhere: NOT APPLIED, the old text is in the file 0 times/m, 'old text that is missing');
	like($out, qr/^twice: NOT APPLIED, the old text is in the file 2 times/m, 'old text that is there twice');
	like($out, qr/^same: NOT APPLIED/m, 'a mutant that changes nothing');
	like($out, qr/^two lines \(line 2\): FAILED/m, 'old text over two lines');
	like($out, qr/^3 FAILED, 1 KILLED, 2 NO BUILD, 3 NOT APPLIED, 1 SURVIVED\. limit\.pl is byte for byte as it was\.$/m, 'the sum');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
	is_deeply([leftovers()], [], 'and no copy of it stays behind');
};

subtest 'a build of its own' => sub {
	my $dir = project();
	my @args = ('--build', "'$^X' -c limit.pl", '--', $^X, 'check.pl');
	my ($out) = mutate($dir, mutant('<= 10;', '<= 10; }}}', 'accepts', 'broken') . mutant('return', 'print "SyntaxError\n"; return 0; return', 'SyntaxError', 'words'), @args);
	like($out, qr/^broken \(line 3\): NO BUILD, so/m, 'a build that fails is no kill');
	like($out, qr/^words \(line 3\): KILLED/m, 'after a good build the words of the output are no sign');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
};

subtest 'tests that are red already' => sub {
	my $dir = project();
	write_file("$dir/check.pl", "print \"red anyway\\n\"; exit 1;\n");
	my ($out, $code) = mutate($dir, mutant('<= 10', '< 10', 'red'));
	is($code, 1, 'the run stops');
	like($out, qr/^The tests are not green without a mutant \(exit 1\).*\n  \| red anyway/, 'and says why');
	unlike($out, qr/KILLED/, 'nothing counts as killed');
};

subtest 'every byte' => sub {
	my %text = (
		'CRLF' => $LIMIT =~ s/\n/\r\n/gr,
		'both line ends' => $LIMIT =~ s/\{\n/{\r\n/r,
		'no final newline' => $LIMIT =~ s/\n\z//r,
		'CRLF and no final newline' => $LIMIT =~ s/\n/\r\n/gr =~ s/\r\n\z//r,
		'bytes that are no UTF-8' => "# \xff\xfe\x00\xe9\n$LIMIT",
	);
	for my $name (sort keys %text) {
		my $dir = project($text{$name});
		write_file("$dir/check.pl", "open my \$in, '<:raw', 'limit.pl'; my \$t = join '', <\$in>; open my \$o, '>>:raw', 'seen'; print \$o \$t, '|'; $CHECK");
		my ($out) = mutate($dir, mutant("\tmy (\$count) = \@_;\n\treturn \$count <= 10;", "\tmy (\$count) = \@_;\n\n\treturn \$count < 10;", 'BROKEN'));
		if ($name eq 'both line ends') {
			like($out, qr/KILLED/, "$name: killed");
		}
		else {
			my $eol = $name =~ /CRLF/ ? "\r\n" : "\n";
			my $seen = (split /\|/, read_file("$dir/seen"))[1];
			is($seen, $text{$name} =~ s/\@_;\r?\n\treturn \$count <=/\@_;$eol$eol\treturn \$count </r, "$name: the mutant has the line ends of the file");
		}
		is(read_file("$dir/limit.pl"), $text{$name}, "$name: the file is as it was");
	}
};

subtest 'one line becomes two' => sub {
	my $dir = project($LIMIT =~ s/\n/\r\n/gr);
	write_file("$dir/check.pl", "open my \$in, '<:raw', 'limit.pl'; open my \$o, '>:raw', 'seen'; print \$o join '', <\$in>;");
	my ($out) = mutate($dir, mutant('return $count <= 10;', "\$count++;\n\treturn \$count <= 10;"));
	like($out, qr/SURVIVED/, 'the mutant ran');
	is(read_file("$dir/seen"), $LIMIT =~ s/return/\$count++;\n\treturn/r =~ s/\n/\r\n/gr, 'with the line ends of the file');
};

subtest 'the file itself stays' => sub {
	my $dir = project();
	chmod 0755, "$dir/limit.pl";
	my @before = stat "$dir/limit.pl";
	write_file("$dir/check.pl", "open my \$o, '>>', 'times'; print \$o ((stat 'limit.pl')[9], \"\\n\"); $CHECK");
	mutate($dir, join '', map { mutant('<= 10', "<= 1$_") } 1 .. 3);
	my @after = stat "$dir/limit.pl";
	is("@after[1, 2]", "@before[1, 2]", 'it is the same file with the same rights');
	my @times = (split(/\n/, read_file("$dir/times")), $after[9]);
	my %different = map { $_ => 1 } @times;
	is(scalar keys %different, 5, 'no two versions share a second, by which Python and others would confuse them');
	SKIP: {
		link "$dir/limit.pl", "$dir/other.pl" or skip 'no hard links here', 2;
		my ($out, $code) = mutate($dir, mutant('<= 10', '< 10'));
		isnt($code, 0, 'a file with several names is refused');
		like($out, qr/hard links/, 'with the reason');
	}
};

subtest 'a command that hangs' => sub {
	my $dir = project();
	# The child of a child writes a file if it outlives the limit.
	if ($WINDOWS) {
		write_file("$dir/outer.cmd", "\@cmd /c .\\inner.cmd\r\n\@rem\r\n");
		write_file("$dir/inner.cmd", "\@ping -n 6 127.0.0.1 >nul\r\n\@echo late >late\r\n");
	}
	my $late = $WINDOWS ? 'cmd /c ".\outer.cmd"' : "'$^X' -e 'sleep 5'; echo late >late";
	write_file("$dir/slow.sh", "grep -q '<= 10' limit.pl && exit 0\necho started\n($late) &\nwait\n");
	my $start = time;
	{
		local $ENV{MSYS2_ARG_CONV_EXCL} = '*';
		my ($out, $code) = mutate($dir, mutant('<= 10', '< 10', 'started'), '--seconds', 2, '--', 'sh slow.sh');
		is($code, 0, 'the run ends');
		like($out, qr/TIMEOUT after 2 s, so it is not killed\n  \| started/, 'a hang is no kill');
	}
	cmp_ok(time - $start, '<', 15, 'without waiting for the command');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
	sleep 6;
	ok(!-e "$dir/late", 'and nothing of the command is left running');
};

# Starts a run whose tests hang on the mutant, and waits until it is there.
sub hanging {
	my ($dir) = @_;
	write_file("$dir/wait.pl", "$CHECK" =~ s/exit.*//sr . "sleep 20 if !allowed(10); exit 0;\n");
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
	my $pid = hanging($dir);
	my ($busy, $code) = mutate($dir, mutant('< 10', '> 10'));
	isnt($code, 0, 'a second run in the same project is refused');
	like($busy, qr/^Another mutation run is at work/, 'with the reason');
	like((run($dir, '', '--recover'))[0], qr/^There is nothing to restore/, 'a run that is at work is left alone');
	like(read_file("$dir/limit.pl"), qr/< 10/, 'with its mutant');

	kill 'KILL', $pid;
	waitpid $pid, 0;
	like(read_file("$dir/limit.pl"), qr/< 10/, 'the mutant stays in the file');
	my ($out) = run($top, '', '--recover', '--hook');
	require JSON::PP;
	my $said = JSON::PP->new->utf8->decode($out);
	like($said->{systemMessage}, qr/Restored .*my shop \x{436}\x{e9} .*limit\.pl, which an interrupted/, 'the hook tells the user');
	is($said->{hookSpecificOutput}{additionalContext}, $said->{systemMessage}, 'and Claude');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
	is((run($top, '', '--recover', '--hook'))[0], '', 'then the hook is silent');

	$pid = hanging($dir);
	kill 'KILL', $pid;
	waitpid $pid, 0;
	($out, $code) = mutate($dir, mutant('<= 10', '< 10', 'BROKEN'));
	like($out, qr/^Restored .*\n.*green.*\n(?:.*\n)+.*KILLED/, 'the next run puts the file back first');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
};

subtest 'an edit of the user meanwhile' => sub {
	my $mine = $LIMIT . "# my own words\n";
	my $dir = project();
	my $change = "open my \$o, '>:raw', 'limit.pl'; print \$o \"mine\"; close \$o;";
	write_file("$dir/check.pl", "$CHECK" =~ s/exit.*//sr . "if (!allowed(10)) { $change exit 1 } exit 0;\n");
	my ($out, $code) = mutate($dir, mutant('<= 10', '< 10') . mutant('<= 10', '< 9'));
	is($code, 3, 'the run ends as failed');
	like($out, qr/^NOT RESTORED: .*limit\.pl, because someone else has changed it/m, 'and says so');
	is(read_file("$dir/limit.pl"), 'mine', 'the edit is not overwritten');
	my ($folder) = $out =~ m{original in (.*)/original};
	is(read_file("$folder/original"), $LIMIT, 'the original is where the message says');
	($out, $code) = mutate($dir, mutant('mine', 'yours'));
	is($code, 3, 'nothing else is mutated before that is settled');
	is(read_file("$dir/limit.pl"), 'mine', 'the edit is still there');
	write_file("$dir/limit.pl", $LIMIT);
	is((run($dir, '', '--recover', '--hook'))[0], '', 'putting the original back settles it');
	is_deeply([leftovers()], [], 'without leftovers');

	$dir = project();
	write_file("$dir/check.pl", "open my \$o, '>>:raw', 'limit.pl'; print \$o \"# my own words\\n\"; exit 0;\n");
	($out, $code) = mutate($dir, mutant('<= 10', '< 10'));
	is($code, 1, 'a change before the mutant is written stops the run');
	is(read_file("$dir/limit.pl"), $mine, 'and stays');
};

subtest 'a reader that leaves early' => sub {
	my $dir = project();
	write_file("$top/input", join '', map { mutant('<= 10', "<= 1$_") } 1 .. 3);
	system 'sh', '-c', 'cd "$1" && "$2" "$3" --data "$4" --file limit.pl -- "$2" check.pl <"$5" | head -1 >/dev/null; sleep 1',
		'sh', $dir, $^X, $script, $data, "$top/input";
	ok(wait_for(sub { !leftovers() }), 'the run ends');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
};

subtest 'wrong calls' => sub {
	my $dir = project();
	for (['no mutant', ''], ['words around', "x\n" . mutant('<= 10', '< 10')], ['an open block', "<<<<<<< a\n<= 10\n=======\n"]) {
		my ($name, $input) = @$_;
		my ($out, $code) = mutate($dir, $input);
		ok($code && $out =~ /^There is no mutant/, "$name is refused");
	}
	my ($out, $code) = run($dir, mutant('a', 'b'), '--file', 'nothing.pl', '--', 'true');
	ok($code && $out =~ /^There is no file nothing\.pl/, 'so is a file that is not there');
	($out, $code) = run($dir, mutant('a', 'b'), '--file', 'limit.pl');
	ok($code && $out =~ /^Usage/, 'and a call without tests');
	is(read_file("$dir/limit.pl"), $LIMIT, 'the file is as it was');
};

chdir '/';
done_testing;
