use strict;
use warnings;
use Cwd ();
use Digest::MD5 ();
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
	like($out, qr/^NOT RESTORED: .*limit\.pl, because it holds neither the original nor the mutant/m, 'and says so');
	is(read_file("$dir/limit.pl"), 'mine', 'the edit is not overwritten');
	like($out, qr/until then no mutation run of this plugin starts in this project\./, 'whose runs have to wait');
	my ($folder) = $out =~ m{Then delete the folder (.*): until};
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
	# One may meet the instant between the last look and the write, which no
	# program can close. This is a rough check: the next two are strict.
	cmp_ok(scalar @lost, '<', 2, "no edit is lost, whenever it is saved: @lost");
	my %codes = map { $_->[4] => 1 } @runs;
	cmp_ok(scalar(keys %codes), '>', 1, 'the edits met different parts of the run: ' . join ' ', sort keys %codes);
	run($top, '', '--recover');
	unlink glob "'$data/running'/*/*";
};

subtest 'an edit at every wait' => sub {
	# In one process, whose waits do not wait: the n-th saves an edit. The time of
	# the file lies ahead, so each write has to wait as long as it ever does.
	write_file("$top/waits.pl", <<'END');
my ($script, $data) = splice @ARGV, 0, 2;
require $script;
my ($first, $at, $write, $wait, $met);
my $replace = \&main::replace;
no warnings;
*main::replace = sub { $write++; $wait = 0; utime 2e9, 2e9, $_[0]; $replace->(@_) };
*main::sleep = sub {
	return select undef, undef, undef, $_[0] if (caller 1)[3] ne 'main::replace' && (caller 2)[3] ne 'main::replace';
	if (++$wait == $at && $write == $first) {
		$met = 1;
		open my $out, '>:raw', 'limit.pl';
		print $out "my own words\n";
	}
	utime 2e9, 2e9, 'limit.pl';
};
open my $say, '>&', \*STDOUT;
open my $text, '<:raw', 'limit.pl';
my $original = join '', <$text>;
for (1, 2) {
	($first, $at) = ($_, 0);
	do {
		$at++;
		open my $out, '>:raw', 'limit.pl';
		print $out $original;
		close $out;
		utime 2e9, 2e9, 'limit.pl';
		unlink glob "'$data/running'/*/*";
		($write, $met) = (0, 0);
		close STDIN;
		open STDIN, '<', 'input';
		open STDOUT, '>', 'said';
		@ARGV = ('--data', $data, '--file', 'limit.pl', '--', 'true');
		main::main();
		open my $in, '<:raw', 'limit.pl';
		print $say "$first $at ", (join('', <$in>) eq "my own words\n" ? 'kept' : 'LOST'), "\n" if $met;
	} while $met;
}
END
	my $dir = project();
	write_file("$dir/input", mutant('<= 10', '< 10'));
	my @said = split /\n/, `cd '$dir' && '$^X' '$top/waits.pl' '$SCRIPT' '$data' 2>&1`;
	is_deeply([grep { !/^[12] \d+ kept\z/ } @said], [], 'none is lost');
	for my $case ([1, 'when the mutant goes in'], [2, 'when it is taken out']) {
		my $count = grep { /^$case->[0] / } @said;
		cmp_ok($count, '>', 40, "$case->[1]: $count waits, an edit at each");
	}
	unlink glob "'$data/running'/*/*";
};

subtest 'the instant that is left' => sub {
	require $SCRIPT;
	no warnings 'redefine';
	my ($looked, $shortest) = (0, 9);
	my $whole = \&main::write_all;
	local *main::write_all = sub {
		my $took = time - $looked;
		$shortest = $took if $took < $shortest;
		return $whole->(@_);
	};
	my $file = project() . '/limit.pl';
	for (1 .. 40) {
		write_file($file, $LIMIT);
		utime 1, 1, $file;
		main::replace($file, sub { $looked = time; 1 }, "$LIMIT# $_\n", 1);
	}
	# The shortest: any other may have met a busy moment of the computer.
	cmp_ok($shortest, '<', 0.002, sprintf 'between the look and the write there is nothing else to do: %.2f ms', $shortest * 1000);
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
	my ($job) = main::job_of(main::real("$dir/limit.pl")) =~ m{([^/]+)\z};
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

# Mutants and edits that together leave a text which looks like a write that was
# cut short, because the one takes away as much as the other adds.
my @ALIKE = (
	['<= 10', '< 10', 'PRICE = 1000', 'PRICE = 100'],
	['return $count <= 10', 'return $count<9', 'return not 0', 'return 0'],
	['<= 10', '<= 100', 'PRICE = 1000', 'PRICE = 10000'],
);
sub alike {
	my ($from, $to, $theirs, $mine) = @{$_[0]};
	my $text = $LIMIT =~ s/1;\n\z/our \$PRICE = 1000;\nsub sold { return not 0 }\n1;\n/r;
	# Both directions of the edit, and by the caller of the mutant.
	return ([$text, $from, $to, $theirs, $mine], [$text =~ s/\Q$theirs\E/$mine/r, $from, $to, $mine, $theirs],
		[$text =~ s/\Q$from\E/$to/r, $to, $from, $theirs, $mine], [$text =~ s/\Q$from\E/$to/r =~ s/\Q$theirs\E/$mine/r, $to, $from, $mine, $theirs]);
}

subtest 'an edit that looks like a write cut short' => sub {
	my @cases = map { alike($_) } @ALIKE;
	while (my @some = splice @cases, 0, 3) {
		my @runs;
		for my $case (@some) {
			my ($text, $old, $new, $theirs, $mine) = @$case;
			my $edited = $text =~ s/\Q$old\E/$new/r =~ s/\Q$theirs\E/$mine/r;
			my $dir = project($text);
			write_file("$dir/before", $text);
			write_file("$dir/mine", $edited);
			my $pid = start($dir, mutant($old, $new), '--file', 'limit.pl', '--', 'cmp -s limit.pl before || cat mine >limit.pl');
			push @runs, [$pid, $dir, $edited, "$old -> $new, $theirs -> $mine"];
		}
		for (@runs) {
			my ($pid, $dir, $edited, $name) = @$_;
			waitpid $pid, 0;
			my ($code, $out) = ($? >> 8, read_file("$dir/said"));
			is(read_file("$dir/limit.pl"), $edited, "$name: the edit stays");
			ok($code == 3 && $out =~ /^NOT RESTORED: /m && $out !~ /byte for byte/, 'and nobody calls the file restored');
		}
	}
	unlink glob "'$data/running'/*/*";
	my ($case) = (alike($ALIKE[0]))[1];
	my ($text, $old, $new, $theirs, $mine) = @$case;
	my ($dir, $job) = killed($text, $new);
	my $edited = read_file("$dir/limit.pl") =~ s/\Q$theirs\E/$mine/r;
	write_file("$dir/limit.pl", $edited);
	my ($out, $code) = run($dir, '', '--recover');
	is(read_file("$dir/limit.pl"), $edited, 'after a killed run: the edit stays');
	like($out, qr/^NOT RESTORED: .*someone has edited it, or a write was cut short/, 'and is told');
	like($out, qr/git diff --no-index "$_" ".*limit\.pl"\n/, 'with a way to compare') for map { ".*/$_" } 'original', 'mutant';
	ok(-e "$job/original" && -e "$job/mutant", 'both copies are there');

	# The way out that the message names.
	($out, $code) = mutate($dir, mutant($mine, 'x'));
	is($code, 3, 'no run starts before that is settled');
	my ($folder) = $out =~ /Then delete the folder (.*): until/;
	remove_tree($folder);
	write_file("$dir/limit.pl", $edited = $edited =~ s/\Q$new\E/$old/r);
	($out, $code) = mutate($dir, mutant($old, $new, 'BROKEN'));
	like($out, qr/KILLED/, 'after deleting the folder it does');
	is(read_file("$dir/limit.pl"), $edited, 'and the edit is still there');
};

subtest 'any small edit' => sub {
	require $SCRIPT;
	no warnings qw(redefine once);
	local *main::native = sub { $_[0] };
	my ($seed, $cases) = ($ENV{SEED} // 20, $ENV{CASES} // 1200);
	srand $seed;
	my $dir = project();
	my $file = Cwd::abs_path("$dir/limit.pl");
	my $job = "$data/running/" . 'a' x 32;
	make_path($job);
	my @pieces = ('a', 'a', '0', '0', '1', ' ', "\n", "\r\n", 'ab', '100', "}\n", "\t", "return 0;\n");
	my $some = sub { join '', map { $pieces[rand @pieces] } 1 .. 1 + rand $_[0] };
	my $change = sub {
		my ($text) = @_;
		my $at = int rand length $text;
		my $length = 1 + int rand 20;
		my $there = substr $text, $at, $length;
		my $how = int rand 4;
		substr($text, $at, $how == 0 || $how == 3 ? $length : 0) = $how == 0 ? '' : $how == 1 ? $there : substr $some->(20), 0, $length;
		return $text;
	};
	my (%count, @wrong);
	for my $number (1 .. $cases) {
		my $original = $some->(60) . $some->(5);
		my $mutant = $change->($original);
		redo if $mutant eq $original;
		# What this process has left there itself: the mutant, or a part of a write.
		my $part = $number % 3 ? undef : substr($mutant, 0, 1 + rand length $mutant) =~ s/\z//r;
		$part .= length $original > length $part ? substr $original, length $part : '' if defined $part;
		my $left = $part // $mutant;
		my $now = $number % 10 ? $change->($left) : $left;
		my $ours = $now eq $left || $now eq $mutant || $now eq $original;
		write_file($file, $now);
		utime 1, 1, $file;
		my $well;
		if ($number % 3 == 1) {
			write_file("$job/original", $original);
			write_file("$job/mutant", $mutant);
			write_file("$job/record", main::fields(path => $file, project => $dir, original => Digest::MD5::md5_hex($original), mutant => Digest::MD5::md5_hex($mutant)));
			($well) = main::recover($job);
		}
		else { $well = main::restore($file, $original, $mutant, $part) eq '' }
		my $is = read_file($file);
		$count{$ours ? 'ours' : 'edited'}++;
		push @wrong, $number if $ours ? !$well || $is ne $original : $well || $is ne $now;
	}
	is_deeply(\@wrong, [], "seed $seed: no edit is lost or called restored, and without one the original comes back");
	cmp_ok($count{$_}, '>', $cases / 20, "$_: $count{$_} cases") for 'ours', 'edited';
	remove_tree($job);
};

subtest 'a write that was cut short' => sub {
	# After a crash nobody knows whose text a mix of both versions is.
	my $long = join '', map { "# line $_\n" } 1 .. 2000;
	my ($dir, $job) = killed("$LIMIT$long", '<= 100 + 23');
	my $mix = substr(read_file("$dir/limit.pl"), 0, 4096) . substr "$LIMIT$long", 4096;
	write_file("$dir/limit.pl", $mix);
	my ($out, $code) = run($dir, '', '--recover');
	ok($code == 3 && $out =~ /^NOT RESTORED/ && read_file("$dir/limit.pl") eq $mix, 'after a crash it is told and left as it is');
	remove_tree($job);

	# A run whose writes into the project break off after so many bytes, as on a
	# full disk: the first of them, or the first two.
	write_file("$top/short.pl", <<'END');
my ($script, $times, $edit) = splice @ARGV, 0, 3;
require $script;
my $whole = \&main::write_all;
no warnings;
*main::write_all = sub {
	my ($out, $text) = @_;
	return $whole->(@_) if (caller 1)[3] ne 'main::replace' || $times-- <= 0;
	# Not the same number twice: the second would take away all of the first.
	my $count = $whole->($out, substr $text, 0, 20 + 15 * $times);
	if ($edit) { open my $mine, '>>', 'limit.pl'; print $mine "# mine\n" }
	$! = 28;
	return $count;
};
exit main::main();
END
	for my $case ([1, 0], [2, 0], [1, 1]) {
		my ($times, $edit) = @$case;
		$dir = project($long);
		write_file("$dir/input", mutant("# line 1\n# line 2\n", "# another line\n"));
		system 'sh', '-c', 'cd "$1" && shift && "$@" --file limit.pl -- true <input >said 2>&1', 'sh', $dir, $^X, "$top/short.pl", $SCRIPT, $times, $edit, '--data', $data;
		$code = $? >> 8;
		my $said = read_file("$dir/said");
		if ($edit) {
			like(read_file("$dir/limit.pl"), qr/# mine\n\z/, 'an edit after a write that broke off stays');
			ok($code == 3 && $said =~ /^NOT RESTORED/m, 'and is told');
			next;
		}
		is(read_file("$dir/limit.pl"), $long, "$times broken off: the run knows what it has left there, and puts the original back");
		like($said, qr/^Stopped: The mutant could not be written.*\nlimit\.pl is byte for byte/m, 'and says so');
	}
	unlink glob "'$data/running'/*/*";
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
	write_file("$dir/lib/wait.pl", "open my \$in, '<', '$dir/lib/limit.pl'; sleep 300 if !grep { /<= 10/ } <\$in>;");
	my $pid = start($dir, mutant('<= 10', '< 10'), '--file', 'lib/limit.pl', '--seconds', 300, '--', $^X, 'lib/wait.pl');
	ok(wait_for(sub { read_file("$dir/lib/limit.pl") =~ /< 10/ }), 'the mutant is in the file');
	my @names = (["$dir/lib", 'limit.pl']);
	push @names, ["$dir/lib", 'LIMIT.PL'], [other_name("$dir/lib"), 'limit.pl'] if $WINDOWS;
	# This one is another file of the same project.
	write_file("$dir/lib/other.pl", $LIMIT);
	push @names, [other_name($dir), 'lib/other.pl'];
	for (@names) {
		my ($from, $name) = @$_;
		my ($out, $code) = run($from, mutant('< 10', '> 10'), '--file', $name, '--', 'true');
		ok($code && $out =~ /^Another mutation run is at work/, "a second run by the name $from/$name is refused");
	}
	kill 'TERM', $pid;
	waitpid $pid, 0;
	is(read_file("$dir/lib/limit.pl"), $LIMIT, 'the file is as it was');
	is(main::job_of('/a/Limit.pl'), main::job_of('/A/limit.PL'), 'names that differ in case only are one');
};

done_testing;
