use strict;
use warnings;
use Cwd ();
use File::Path qw(make_path remove_tree);
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Time::HiRes qw(time sleep);
use Sandbox;

# What someone else has written into the file is never overwritten.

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
	is((run($dir, '', '--recover', '--hook', 'SessionStart'))[0], '', 'putting the original back settles it');
	is_deeply([leftovers()], [], 'without leftovers');

	$dir = project();
	write_file("$dir/check.pl", "open my \$o, '>>:raw', 'limit.pl'; print \$o \"# my own words\\n\"; exit 0;\n");
	($out, $code) = mutate($dir, mutant('<= 10', '< 10'));
	is($code, 1, 'a change before the mutant is written stops the run');
	is(read_file("$dir/limit.pl"), $mine, 'and stays');
};

subtest 'an edit after the last mutant' => sub {
	my $dir = project();
	write_file("$dir/check.pl", "open my \$o, '>>:raw', 'limit.pl'; print \$o \"# my own words\\n\"; exit 0;\n");
	my ($out, $code) = mutate($dir, mutant('not there', 'x'));
	like($out, qr/^1 NOT APPLIED\. .*someone else has changed it since\. That version stays/m, 'is told instead of a success');
	is($code, 1, 'as a failure');
	is(read_file("$dir/limit.pl"), "$LIMIT# my own words\n", 'and stays');
};

subtest 'edits at many moments' => sub {
	# Around the moment when the mutant goes in and when it is taken out, each of
	# which waits for the next second. The tests themselves are short.
	my @runs;
	my @moments = map { $_ * 0.13 } 0 .. 23;
	while (my @some = splice @moments, 0, 6) {
		my @now;
		for my $moment (@some) {
			my $dir = project();
			write_file("$dir/check.pl", "$CHECK" =~ s/exit.*//sr . "exit 1 if !allowed(10); exit 0;\n");
			my $pid = start($dir, mutant('<= 10', '< 10', 'BROKEN'), '--file', 'limit.pl', '--', $^X, 'check.pl');
			my $editor = fork // die;
			if (!$editor) {
				wait_for(sub { (read_file("$dir/said") // '') =~ /green/ });
				sleep $moment;
				write_file("$dir/limit.pl", "my own words\n");
				require POSIX;
				POSIX::_exit(0);
			}
			push @now, [$dir, $pid, $editor, $moment];
		}
		waitpid $_->[2], 0 for @now;
		for (@now) { waitpid $_->[1], 0; push @runs, [@$_, $? >> 8] }
	}
	my @lost = map { sprintf '%.2f s', $_->[3] } grep { read_file("$_->[0]/limit.pl") ne "my own words\n" } @runs;
	is_deeply(\@lost, [], 'no edit is lost, whenever it is saved');
	my %codes = map { $_->[4] => 1 } @runs;
	cmp_ok(scalar(keys %codes), '>', 1, 'the edits met different parts of the run: ' . join ' ', sort keys %codes);
	run($top, '', '--recover');
	unlink glob "'$data/running'/*/*";
};

# A run that was killed with its mutant in the file.
sub killed {
	my $dir = project($_[0]);
	write_file("$dir/wait.pl", "open my \$in, '<', 'limit.pl'; sleep 20 if !grep { /<= 10/ } <\$in>;");
	my $pid = start($dir, mutant('<= 10', $_[1] // '< 10'), '--file', 'limit.pl', '--', $^X, 'wait.pl');
	wait_for(sub { read_file("$dir/limit.pl") !~ /<= 10;/ });
	kill 'KILL', $pid;
	waitpid $pid, 0;
	my ($job) = grep { read_file($_) =~ /\Q@{[ (split m{ }, $dir)[-1] ]}\E\/limit/ } glob "'$data/running'/*/record";
	$job =~ s{/record\z}{};
	return ($dir, $job);
}

subtest 'copies that are not there' => sub {
	my $dir = project();
	my $gone = "for f in '$data'/running/*/original; do rm -f \"\$f\"; done";
	my ($out, $code) = mutate($dir, mutant('<= 10', '< 10'), '--', "grep -q '<= 10' limit.pl || { $gone; exit 1; }");
	is(read_file("$dir/limit.pl"), $LIMIT, 'a run puts the file back from its memory');
	like($out, qr/^1 FAILED\. limit\.pl is byte for byte/m, 'and says so');

	for my $how ('gone', 'cut short', 'a folder') {
		my ($dir, $job) = killed();
		my $before = read_file("$dir/limit.pl");
		unlink "$job/original" if $how ne 'cut short';
		mkdir "$job/original" if $how eq 'a folder';
		write_file("$job/original", substr $LIMIT, 0, 20) if $how eq 'cut short';
		($out, $code) = run($dir, '', '--recover');
		is(read_file("$dir/limit.pl"), $before, "the copy is $how: nothing is written");
		is($code, 3, 'the end is a failure');
		like($out, qr/^NOT RESTORED: .*limit\.pl, because its copies cannot be read or are damaged/, 'with the reason');
		ok(-e "$job/mutant" && -e "$job/record", 'what there is of the copies stays');
		rmdir "$job/original";
		unlink glob "'$job'/*";
	}
	is_deeply([leftovers()], [], 'no other leftovers');
};

subtest 'the record' => sub {
	my $dir = project();
	my ($out, $code) = mutate($dir, mutant('<= 10', '<= 11'), '--',
		"grep -q '<= 10' limit.pl || { cat '$data'/running/*/original >seen; cat '$data'/running/*/record >record; ls -ln '$data'/running/*/original >rights; }; exit 0");
	is(read_file("$dir/seen"), $LIMIT, 'the original is there while the mutant is tested');
	like(read_file("$dir/record"), qr/^path=.*limit\.pl$/m, 'with a record of its place');
	SKIP: {
		skip 'rights are different here', 1 if $WINDOWS;
		like(read_file("$dir/rights"), qr/^-rw-------/, 'for the eyes of the user only');
	}

	# If the copies cannot be kept, the file must not have been touched.
	require $SCRIPT;
	$dir = project();
	my ($job) = main::job_of(Cwd::abs_path("$dir/limit.pl")) =~ m{([^/]+)\z};
	make_path("$data/running/$job/mutant/x");
	write_file("$dir/check.pl", "open my \$o, '>>', 'seen'; open my \$in, '<', 'limit.pl'; print \$o grep { /10/ } <\$in>;");
	($out, $code) = mutate($dir, mutant('<= 10', '< 10'));
	isnt($code, 0, 'without a copy there is no mutant');
	unlike(read_file("$dir/seen"), qr/< 10/, 'no test has seen one');
	is(read_file("$dir/limit.pl"), $LIMIT, 'and the file is as it was');
	remove_tree("$data/running/$job");

	my ($killed, $folder) = killed();
	rename "$folder/record", "$folder/record.new";
	write_file("$killed/limit.pl", $LIMIT);
	is((run($killed, '', '--recover'))[0], "There is nothing to restore.\n", 'a record that was not finished counts as none');
	($killed, $folder) = killed();
	my $before = read_file("$killed/limit.pl");
	write_file("$folder/record", 'pa');
	($out, $code) = run($killed, '', '--recover');
	ok($code == 3 && $out =~ /^NOT RESTORED: .*record cannot be read/, 'a damaged one is told');
	is(read_file("$killed/limit.pl"), $before, 'and nothing is written');
	unlink glob "'$folder'/*";
};

subtest 'a write that was cut short' => sub {
	my $long = join '', map { "# line $_\n" } 1 .. 2000;
	for my $new ('< 10', '<= 100 + 23') {
		my ($dir, $job) = killed("$LIMIT$long", $new);
		my $mutant = read_file("$dir/limit.pl");
		my $original = "$LIMIT$long";
		write_file("$dir/limit.pl", substr($mutant, 0, 4096) . substr $original, 4096);
		run($dir, '', '--recover');
		is(read_file("$dir/limit.pl"), $original, "$new: the mutant was half in");
		($dir, $job) = killed("$LIMIT$long", $new);
		write_file("$dir/limit.pl", substr($original, 0, 4096) . substr $mutant, 4096);
		run($dir, '', '--recover');
		is(read_file("$dir/limit.pl"), $original, "$new: the original was half in");
	}
	# These look alike, but someone may have made them.
	my %edit = ('a line less at the end' => sub { $_[0] =~ s/1;\n\z//r }, 'no final newline' => sub { $_[0] =~ s/\n\z//r }, 'nothing' => sub { '' });
	for my $name (sort keys %edit) {
		my ($dir, $job) = killed(undef, '<= 10000');
		my $mine = $edit{$name}->(read_file("$dir/limit.pl"));
		write_file("$dir/limit.pl", $mine);
		my ($out, $code) = run($dir, '', '--recover');
		ok($code == 3 && read_file("$dir/limit.pl") eq $mine, "$name: is left as it is");
		unlink glob "'$job'/*";
	}
	my ($dir, $job) = killed(undef, '<= 10000');
	write_file("$dir/limit.pl", "$LIMIT\n");
	run($dir, '', '--recover');
	is(read_file("$dir/limit.pl"), "$LIMIT\n", 'the original with a line more: is left as it is');
	unlink glob "'$job'/*";
};

subtest 'success is only told of what was read again' => sub {
	require $SCRIPT;
	my $dir = project();
	my $file = "$dir/limit.pl";
	my $mutant = $LIMIT =~ s/<=/</r;
	write_file($file, $mutant);
	{
		no warnings 'redefine';
		local *main::replace = sub { return ('done', '') };
		isnt(main::restore($file, $LIMIT, $mutant), '', 'a write that did nothing is a failure');
	}
	is(main::restore($file, $LIMIT, $mutant), '', 'a real one is not');
	is(read_file($file), $LIMIT, 'the original is back');
	open my $closed, '>', "$dir/other" or die;
	{
		no warnings;
		is(main::read_all($closed), undef, 'what cannot be read to the end counts as not read');
	}
	my ($put) = main::replace($file, sub { 0 }, 'x', 1);
	is("$put " . read_file($file), "other $LIMIT", 'nothing is written over a text that is not ours');
	my $asked = 0;
	write_file($file, $LIMIT);
	main::replace($file, sub { $asked = (CORE::time() > (stat $file)[9]); 1 }, $mutant, 1);
	ok($asked, 'the text is looked at after the wait for the next second, not before');
};

subtest 'one run for a file' => sub {
	# Without git, the folder of the call is the project: two of them, one file.
	my $dir = project();
	rmdir "$dir/.git";
	mkdir "$dir/lib";
	rename "$dir/limit.pl", "$dir/lib/limit.pl";
	write_file("$dir/lib/wait.pl", "open my \$in, '<', '$dir/lib/limit.pl'; sleep 20 if !grep { /<= 10/ } <\$in>;");
	my $pid = start($dir, mutant('<= 10', '< 10'), '--file', 'lib/limit.pl', '--', $^X, 'lib/wait.pl');
	ok(wait_for(sub { read_file("$dir/lib/limit.pl") =~ /< 10/ }), 'the mutant is in the file');
	my @names = ('limit.pl', $WINDOWS ? 'LIMIT.PL' : ());
	for my $name (@names) {
		my ($out, $code) = run("$dir/lib", mutant('< 10', '> 10'), '--file', $name, '--', 'true');
		ok($code && $out =~ /^Another mutation run is at work/, "a second run by the name $name is refused");
	}
	kill 'TERM', $pid;
	waitpid $pid, 0;
	is(read_file("$dir/lib/limit.pl"), $LIMIT, 'the file is as it was');
	is(main::job_of('/a/Limit.pl'), main::job_of('/A/limit.PL'), 'names that differ in case only are one');
};

done_testing;
