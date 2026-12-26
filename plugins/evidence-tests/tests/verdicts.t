use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Time::HiRes qw(time sleep);
use Sandbox;

# Only a failure for the right reason counts, and the file has the bytes it had.

subtest 'verdicts' => sub {
	my $dir = project();
	my ($out, $code) = mutate($dir,
		mutant('<= 10', '< 10', 'accepts the tenth: BROKEN', 'killed')
		. mutant('<= 10', '<= 11', 'accepts the tenth: BROKEN', 'survived')
		. mutant('<= 10', '< 10', undef, 'no words')
		. mutant('<= 10', '< 10', 'something else', 'other words')
		. mutant('<= 10;', '<= 10; }}}', 'BROKEN', 'broken text')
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
	my ($out) = mutate($dir, mutant('<= 10;', '<= 10; }}}', 'BROKEN', 'broken') . mutant('return', 'print "SyntaxError\n"; return 0; return', 'SyntaxError', 'words'), @args);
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
	umask 022;
	chmod 0755, "$dir/limit.pl";
	my @before = stat "$dir/limit.pl";
	write_file("$dir/check.pl", "open my \$o, '>>', 'times'; print \$o ((stat 'limit.pl')[9], \"\\n\"); open my \$u, '>', 'mask'; printf \$u '%03o', umask; $CHECK");
	mutate($dir, join '', map { mutant('<= 10', "<= 1$_") } 1 .. 3);
	my @after = stat "$dir/limit.pl";
	is("@after[1, 2]", "@before[1, 2]", 'it is the same file with the same rights');
	my @times = (split(/\n/, read_file("$dir/times")), $after[9]);
	my %different = map { $_ => 1 } @times;
	is(scalar keys %different, 5, 'no two versions share a second, by which Python and others would confuse them');
	is(read_file("$dir/mask"), '022', 'the tests run with the umask of the user');
	SKIP: {
		link "$dir/limit.pl", "$dir/other.pl" or skip 'no hard links here', 2;
		my ($out, $code) = mutate($dir, mutant('<= 10', '< 10'));
		isnt($code, 0, 'a file with several names is refused');
		like($out, qr/hard links/, 'with the reason');
	}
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

subtest 'words that are always there' => sub {
	my $dir = project();
	write_file("$dir/check.pl", "print \"allowed_test ran, SyntaxError in a sample is reported\\n\"; $CHECK");
	my ($out) = mutate($dir, mutant('<= 10', '< 10', 'allowed_test', 'name') . mutant('<= 10', '< 10', 'BROKEN', 'reason') . mutant('return', 'die "TabError"; return', 'TabError', 'load'));
	like($out, qr/^name: NOT APPLIED, the output of the green run has "allowed_test" too/m, 'expected words of the green output are refused');
	like($out, qr/^reason \(line 3\): KILLED/m, 'signs of a failed build in the green output are no sign');
	like($out, qr/^load \(line 3\): NO BUILD/m, 'others still are');
};

subtest 'tests that crash' => sub {
	my $dir = project();
	write_file("$dir/check.pl", "$CHECK" =~ s/exit.*/kill 'KILL', \$\$ if !allowed(10); exit 0;/sr);
	my ($out) = mutate($dir, mutant('<= 10', '< 10'));
	like($out, qr/^a wrong limit \(line 3\): FAILED/m, 'have not passed');
};

subtest 'no test ran' => sub {
	my @none = ("Ran 0 tests in 0.000s\n\nOK", "No test files found, exiting with code 0", "ok  \texample.com/a\t0.002s [no tests to run]",
		"?   \texample.com/a\t[no test files]", "\xe2\x84\xb9 tests 0\n\xe2\x84\xb9 pass 0", "running 0 tests\n\ntest result: ok. 0 passed; 0 failed", '  0 passing (1ms)',
		'No tests found, exiting with code 0', '0 examples, 0 failures', 'Tests run: 0, Failures: 0', 'No test matches the given testcase filter',
		"Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds", 'No tests were found!!!');
	my @some = ("running 0 tests\ntest result: ok. 0 passed\nrunning 2 tests\ntest result: ok. 2 passed", "ok  \ta\t0.002s [no tests to run]\nok  \tb\t0.004s", 'silent',
		"No test is available in b.dll.\nTest Run Successful.\nTotal tests: 12\n     Passed:    12", "No test is available in b.dll.\n     Passed:    12",
		"?   \ta\t[no test files]\nok  \tb\t0.1s\tcoverage: 81.0% of statements", "all is well\nfailed tests: 0");
	for my $words (@none, @some) {
		my $dir = project();
		write_file("$dir/words", "$words\n");
		my ($out, $code) = mutate($dir, mutant('<= 10', '< 10'), '--', 'cat words');
		my $name = (split /\n/, $words)[0];
		if (grep { $_ eq $words } @none) { ok($code == 1 && $out =~ /no test ran\. If some did, add --tests-ran\. Nothing was changed/, "refused: $name") }
		else { like($out, qr/SURVIVED/, "accepted: $name") }
	}
	my $dir = project();
	my ($out) = mutate($dir, mutant('<= 10', '< 10'), '--tests-ran', '--', 'echo "no tests found, or so it seems"');
	like($out, qr/SURVIVED/, 'whoever knows better can say so');
};

subtest 'the build' => sub {
	my $dir = project();
	my $build = 'echo x >>times; grep -q red limit.pl && exit 1; cp limit.pl built.pl';
	write_file("$dir/check.pl", $CHECK =~ s/limit/built/r);
	my ($out, $code) = mutate($dir, mutant('<= 10', '< 10', 'BROKEN'), '--build', $build, '--', $^X, 'check.pl');
	like($out, qr/^a wrong limit \(line 3\): KILLED/m, 'comes before the first test run and before each mutant');
	is($code, 0, 'the run ends well');
	is(read_file("$dir/built.pl"), $LIMIT, 'and comes once more after the last one: no mutant stays in what was built');
	($out, $code) = mutate($dir, mutant('<= 10', '< 10; # red'), '--build', $build, '--', $^X, 'check.pl');
	is(read_file("$dir/built.pl"), $LIMIT, 'also when the mutant did not build');

	write_file("$dir/times", '');
	write_file("$dir/limit.pl", "# red\n$LIMIT");
	($out, $code) = mutate($dir, mutant('<= 10', '< 10', 'BROKEN'), '--build', $build, '--', $^X, 'check.pl');
	is($code, 1, 'a build that fails without a mutant stops the run');
	like($out, qr/^The build fails without a mutant \(1\)\. Nothing was changed/, 'with the reason');
	is(read_file("$dir/times"), "x\n", 'at once');
};

subtest 'signs of a failed build' => sub {
	# Loads the script without running it.
	require $SCRIPT;
	my $signs = main::signs();
	like($_, $signs, $_) for
		q{a.ts(1,5): error TS2322: Type 'string' is not assignable to type 'number'.}, q{a.ts:1:5 - error TS2322: Type 'string' is not assignable},
		q{Program.cs(5,9): error CS0103: The name 'x' does not exist in the current context [/a/a.csproj]}, q{main.cpp(3): error C2065: 'x': undeclared identifier},
		'SyntaxError: invalid syntax', "IndentationError: expected an indented block after 'if' statement on line 1", 'TabError: inconsistent use of tabs and spaces in indentation',
		"ModuleNotFoundError: No module named 'nothere'", "ImportError: cannot import name 'nothere' from 'os' (/usr/lib/os.py)",
		'SyntaxError: Unexpected token', "Error: Cannot find module './no'", "Error [ERR_MODULE_NOT_FOUND]: Cannot find package 'no' imported from /a/b.js",
		'Error: Transform failed with 1 error:', '[PARSE_ERROR] Unexpected token',
		'syntax error at h.pl line 1, near "= ;"', 'Execution of h.pl aborted due to compilation errors.', 'Compilation failed in require at i.pl line 1.',
		'PHP Parse error:  syntax error, unexpected token "=" in /a/a.php on line 1', "a.rb:1: syntax errors found (SyntaxError)",
		"FAIL\texample.com/a [build failed]", "FAIL\texample.com/a [setup failed]", './a.go:3:2: syntax error: unexpected newline',
		'error: could not compile `a` (lib test) due to 1 previous error',
		"main.c:3:5: error: expected ';' before 'return'", "main.c:1:10: fatal error: no.h: No such file or directory", "main.c:(.text+0x5): undefined reference to `f'",
		"src/A.java:3: error: ';' expected", "C:\\a b\\A.java:3: error: ';' expected", '[ERROR] COMPILATION ERROR :', 'error: cannot find symbol', 'Execution failed: Compilation failed; see the compiler error output for details.';
	unlike($_, $signs, "no sign: $_") for
		'AssertionError: 0 != 500', "a.go:12: got 3, want 4", '/a/LimitTests.swift:12: error: -[LimitTests testLimit] : XCTAssertEqual failed',
		'/a/LimitTests.swift:12: error: LimitTests.testLimit : XCTAssertEqual failed', 'Error: expected 3 to be 4', 'a.cpp:12: Failure',
		'2026-01-02 10:11:12: error: refused', '10:11:12: error: refused', '[10:11:12:120]: error: refused', '[   LINE   ] --- t.c:45: error: Failure!',
		't.cpp:12: error: Failure in TEST(Limit, Tenth)', 't.cpp:12: error: in "limit/tenth": check allowed(10) has failed', 'thread panicked at src/lib.rs:9:5:';
};

done_testing;
