#!/usr/bin/env perl

# Breaks a file on purpose, one small change at a time, runs the tests on each
# wrong version, and puts the file back byte for byte.
#
#   mutate.pl --data DIR --file FILE [--seconds 60] [--build COMMAND] -- COMMAND < MUTANTS
#   mutate.pl --data DIR --recover [--hook]
#
# MUTANTS are blocks like this one. The old text must be in the file exactly
# once. The last line may hold words that the right failure prints:
#
#   <<<<<<< the limit itself is refused
#   if count > limit:
#   =======
#   if count >= limit:
#   >>>>>>> FAIL: test_accepts_the_limit
#
# The original lies in the data folder while the file is changed, so a later
# run or the hook can put it back after a crash. A file that someone else has
# changed meanwhile is never overwritten.

use strict;
use warnings;
use Cwd ();
use Digest::MD5 qw(md5_hex);
use Fcntl qw(:flock);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();
use Getopt::Long ();
use IO::Handle ();
use POSIX ();
use Time::HiRes qw(time sleep);

umask 077;
binmode $_ for \*STDIN, \*STDOUT;
STDOUT->autoflush(1);

my $USAGE = "Usage: mutate.pl --data DIR --file FILE [--seconds 60] [--build COMMAND] -- COMMAND < MUTANTS\n"
	. "       mutate.pl --data DIR --recover\n";
my $WINDOWS = $^O =~ /cygwin|msys/;
# How compilers and loaders say that the code never ran.
my $NOT_BUILT = qr/\b(?:[Ss]yntax\ ?[Ee]rror|IndentationError|ImportError|ModuleNotFoundError)\b|\berror (?:TS|CS)\d+
	|\[build\ failed\]|could\ not\ compile|COMPILATION\ ERROR|cannot\ find\ symbol|Cannot\ find\ module|Transform\ failed/x;

my %opt = (seconds => 60);
Getopt::Long::Configure('no_auto_abbrev', 'no_ignore_case');
Getopt::Long::GetOptions(\%opt, 'data=s', 'file=s', 'seconds=i', 'build=s', 'recover', 'hook') or die $USAGE;
die $USAGE if !length($opt{data} // '');

my $stopped;
$SIG{$_} = sub { $stopped = "SIG$_[0]" } for qw(INT TERM HUP);

if ($opt{recover}) { recover_all(); exit 0 }
die $USAGE if !length($opt{file} // '') || !@ARGV || $opt{seconds} < 1;
my $path = whole($opt{file});
my @mutants = read_mutants();
my $original = read_file($path) // die "Cannot read $opt{file}: $!\n";
die "$opt{file} is one file under several names (hard links), like a package in a shared store. It is not changed.\n"
	if (stat $path)[3] > 1;

my ($job, $lock) = claim(project_of($path));
if (-e "$job/path") {
	my ($done, $words) = recover($job);
	print "$words\n" if $words;
	exit 3 if !$done;
	$original = read_file($path);
}
exit run_all();

sub run_all {
	my ($code, $seconds, $output) = run_command(@ARGV);
	return stop() if $stopped;
	if ($code ne '0') {
		print "The tests are not green without a mutant (", ($code eq 'timeout' ? "over $opt{seconds} s" : "exit $code"), "). Nothing was changed.\n";
		print shown($output, 30);
		return 1;
	}
	printf "Without a mutant: green in %.1f s\n%s", $seconds, shown($output, 5);

	my %count;
	for my $mutant (@mutants) {
		my ($text, $where) = apply($mutant);
		if (!defined $text) {
			$count{'NOT APPLIED'}++;
			print "\n$mutant->{name}: NOT APPLIED, $where\n";
			next;
		}
		my ($verdict, $about, $lines);
		if ((read_file($path) // '') ne $original) {
			print "\nStopped: someone else has changed $opt{file} meanwhile. That version stays.\n";
			return 1;
		}
		keep("$job/original", $original);
		keep("$job/mutant", $text);
		die "The copy of $opt{file} in $job is not right. Nothing was changed.\n" if (read_file("$job/original") // '') ne $original;
		# From here to recover nothing is printed: the reader of the output may have
		# left, as head does, and that would end this run with the mutant in place.
		keep("$job/path", $path);
		my $why = write_over($path, $text);
		($verdict, $about, $lines) = $why ? ('NOT APPLIED', ", the file cannot be written: $why", '') : judge($mutant) if !$stopped;
		my ($done, $words) = recover($job);
		if (!$done) {
			print "\n$words\n";
			return 3;
		}
		return stop() if $stopped;
		$count{$verdict}++;
		print "\n$mutant->{name} (line $where): $verdict$about\n$lines";
	}
	print "\n", join(', ', map { "$count{$_} $_" } sort keys %count), ". $opt{file} is byte for byte as it was.\n";
	return 0;
}

sub stop {
	print "\nStopped by $stopped. $opt{file} is as it was.\n";
	return 130;
}

# The verdict, more words about it, and the output that shows it.
sub judge {
	my ($mutant) = @_;
	if (defined $opt{build}) {
		my ($code, undef, $output) = run_command($opt{build});
		return ('NO BUILD', ', so it proves nothing', shown($output, 10)) if $code ne '0';
	}
	my ($code, $seconds, $output) = run_command(@ARGV);
	return ('TIMEOUT', " after $opt{seconds} s, so it is not killed", shown($output, 10)) if $code eq 'timeout';
	my $time = sprintf '%.1f s', $seconds;
	return ('SURVIVED', " in $time", shown($output, 3)) if $code eq '0';
	return ('NO BUILD', ' by the look of it, so it proves nothing', shown($output, 20)) if !defined $opt{build} && $output =~ $NOT_BUILT;
	my $words = $mutant->{words};
	return ('FAILED', " in $time, killed only if the reason is the broken rule", shown($output, 30)) if $words eq '';
	return ('FAILED', " in $time, but nowhere is \"$words\": read the reason", shown($output, 30)) if index($output, $words) < 0;
	return ('KILLED', " in $time", shown($output, 12, $words));
}

sub read_mutants {
	my $text = do { local $/; <STDIN> } // '';
	$text =~ s/\r\n/\n/g;
	my @found;
	while ($text =~ s/^<{7}[ \t]*([^\n]*)\n(.*?)^={7}[ \t]*\n(.*?)^>{7}[ \t]*([^\n]*)(?:\n|\z)//ms) {
		my ($name, $old, $new, $words) = ($1, $2, $3, $4);
		s/\n\z// for $old, $new;
		s/\s+\z// for $name, $words;
		push @found, { name => length $name ? $name : 'mutant ' . (@found + 1), old => $old, new => $new, words => $words };
	}
	die "There is no mutant on standard input, or one is not written like this:\n<<<<<<< NAME\nold text\n=======\nnew text\n>>>>>>> WORDS OF THE FAILURE\n"
		if !@found || $text =~ /\S/;
	return @found;
}

# The changed text and the line of the change, or undef and why not.
sub apply {
	my ($mutant) = @_;
	return (undef, 'the old text is empty') if $mutant->{old} eq '';
	return (undef, 'the old and the new text are the same') if $mutant->{old} eq $mutant->{new};
	my @ways = map { my $end = $_; [map { (my $t = $_) =~ s/\n/$end/g; $t } @$mutant{qw(old new)}] } "\n", "\r\n";
	# New lines get the ends that the file has.
	shift @ways if $original =~ /\r\n/ && $original !~ /(?<!\r)\n/;
	my $count = 0;
	for my $way (@ways) {
		my ($old, $new) = @$way;
		my ($at, $from) = (-1, 0);
		$count = 0;
		while ((my $found = index $original, $old, $from) >= 0) {
			$at = $found if !$count++;
			$from = $found + 1;
		}
		next if !$count;
		last if $count > 1;
		my $line = 1 + (substr($original, 0, $at) =~ tr/\n//);
		return (substr($original, 0, $at) . $new . substr($original, $at + length $old), $line);
	}
	return (undef, "the old text is in the file $count times, not once");
}

# Runs a command without input. Returns the exit code or "timeout", the time
# and the output. The output goes through a file: a process that outlives the
# command would keep a pipe open.
sub run_command {
	my @command = @_;
	@command = ('sh', '-c', @command) if @command == 1;
	my $file = File::Temp->new;
	my $start = time;
	my $pid = fork // die "Cannot start a process: $!\n";
	if (!$pid) {
		setpgrp 0, 0;
		$SIG{$_} = 'DEFAULT' for qw(INT TERM HUP);
		open STDIN, '<', File::Spec->devnull;
		open STDOUT, '>&', $file;
		open STDERR, '>&', \*STDOUT;
		{ no warnings 'exec'; exec { $command[0] } @command }
		print STDERR "Cannot run $command[0]: $!\n";
		POSIX::_exit(127);
	}
	my $code;
	while (1) {
		if (waitpid($pid, POSIX::WNOHANG()) == $pid) { $code = $? & 127 ? 'signal ' . ($? & 127) : $? >> 8; last }
		if ($stopped || time - $start > $opt{seconds}) { kill_tree($pid); $code = 'timeout'; last }
		sleep 0.05;
	}
	my $output = '';
	if (open my $in, '<:raw', "$file") { read $in, $output, 20_000_000 }
	$output =~ s/\e\[[\d;?]*[A-Za-z]//g;
	$output =~ s/\r//g;
	return ($code, time - $start, $output);
}

sub kill_tree {
	my ($pid) = @_;
	if ($WINDOWS && open my $in, '<', "/proc/$pid/winpid") {
		# Programs of Windows know nothing of process groups.
		chomp(my $id = <$in> // '');
		local $ENV{MSYS2_ARG_CONV_EXCL} = '*';
		system "taskkill /F /T /PID $id >/dev/null 2>&1" if $id =~ /^\d+\z/;
	}
	kill 'KILL', -$pid, $pid;
	waitpid $pid, 0;
}

# The end of the output, or the lines around the given words.
sub shown {
	my ($output, $most, $words) = @_;
	my @lines = grep { /\S/ } split /\n/, $output;
	if (defined $words) {
		my ($at) = grep { index($lines[$_], $words) >= 0 } 0 .. $#lines;
		splice @lines, 0, $at - 2 if ($at // 0) > 2;
		splice @lines, $most if @lines > $most;
	}
	splice @lines, 0, @lines - $most if @lines > $most;
	return join '', map { tr/\x00-\x08\x0b-\x1f//d; '  | ' . (length > 300 ? substr($_, 0, 300) . '...' : $_) . "\n" } @lines;
}

sub whole {
	my ($file) = @_;
	$file =~ s{\\}{/}g if $WINDOWS;
	die "There is no file $file\n" if !-f $file;
	return Cwd::abs_path($file);
}

sub project_of {
	my ($file) = @_;
	for (my $dir = dirname($file); $dir ne dirname($dir); $dir = dirname($dir)) {
		return $dir if -e "$dir/.git";
	}
	return Cwd::getcwd();
}

# One run at a time in a project: another one would test this one's mutant. The
# system frees the lock when the process ends, however it ends.
sub claim {
	my ($project) = @_;
	(my $data = $opt{data}) =~ s{\\}{/}g if $WINDOWS;
	my $job = ($WINDOWS ? $data : $opt{data}) . '/running/' . md5_hex($project);
	make_path($job);
	my $lock = locked($job) // die "Another mutation run is at work in this project. Run this one after it.\n";
	return ($job, $lock);
}

sub locked {
	my ($job) = @_;
	open my $lock, '>>', "$job/lock" or die "Cannot write into $job: $!\n";
	return flock($lock, LOCK_EX | LOCK_NB) ? $lock : undef;
}

# Puts the original back, unless the file holds something that is neither the
# original nor the mutant. Returns whether all is well, and what to say.
sub recover {
	my ($job) = @_;
	my ($file, $original, $mutant) = map { read_file("$job/$_") } qw(path original mutant);
	my $now = read_file($file);
	my $words = '';
	if (!defined $now || $now ne $original) {
		my $why = !defined $now ? 'it is gone or cannot be read'
			: $now ne $mutant ? 'someone else has changed it meanwhile'
			: write_over($file, $original);
		$why = 'it was written wrongly' if !$why && (read_file($file) // '') ne $original;
		my $name = native($file);
		return (0, "NOT RESTORED: $name, because $why. It may still hold a mutant: compare it with the original in "
			. native($job) . "/original, put it right, and then delete that folder.") if $why;
		$words = "Restored $name, which an interrupted mutation run had left changed.";
	}
	unlink "$job/$_" for qw(path original mutant);
	return (1, $words);
}

sub recover_all {
	my @said;
	my $running = "$opt{data}/running";
	if (opendir my $list, $running) {
		for my $job (map { "$running/$_" } grep { /^\w{32}\z/ } readdir $list) {
			next if !-e "$job/path";
			my $lock = locked($job) // next;
			my (undef, $words) = recover($job);
			push @said, $words if $words;
		}
	}
	if (!$opt{hook}) { print @said ? join("\n", @said) . "\n" : "There is nothing to restore.\n"; return }
	return if !@said;
	require JSON::PP;
	# Paths are bytes here, and in JSON they are letters.
	my $text = join "\n", map { utf8::decode($_); $_ } @said;
	print JSON::PP->new->utf8->canonical->encode({
		systemMessage => "evidence-tests: $text",
		hookSpecificOutput => { hookEventName => 'SessionStart', additionalContext => "evidence-tests: $text" },
	}), "\n";
}

sub read_file {
	open my $in, '<:raw', $_[0] or return undef;
	local $/;
	return <$in> // '';
}

sub keep {
	my ($file, $text) = @_;
	open my $out, '>:raw', $file or die "Cannot write $file: $!\n";
	print {$out} $text;
	$out->flush && $out->sync;
	close $out or die "Cannot write $file: $!\n";
}

# Writes into the same file, so that its rights and links stay. Returns why it
# failed, or ''. Compilers and Python tell versions of a file apart by its time,
# some in whole seconds: two versions never get the same one.
sub write_over {
	my ($file, $text) = @_;
	my $last = int((stat $file)[9] // 0);
	for (1 .. 40) { int(CORE::time()) <= $last ? sleep 0.05 : last }
	my $why;
	for (1 .. 40) {
		# On Windows a process that is just ending may still hold it.
		if (open my $out, '+<:raw', $file) {
			print {$out} $text;
			return '' if $out->flush && truncate($out, length $text) && close $out;
		}
		$why = "$!";
		sleep 0.05;
	}
	return $why;
}

sub native {
	my ($path) = @_;
	return $path if !$WINDOWS;
	open my $pipe, '-|', 'cygpath', '-m', $path or return $path;
	chomp(my $out = <$pipe> // $path);
	return $out;
}
