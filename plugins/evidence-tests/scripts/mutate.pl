#!/usr/bin/env perl

# Breaks a file on purpose, one small change at a time, runs the tests on each
# wrong version, and puts the file back byte for byte.
#
#   mutate.pl --data DIR --file FILE [--proof ID] [--seconds 60] [--build COMMAND] [--tests-ran] -- COMMAND < MUTANTS
#   mutate.pl --data DIR --recover [--stop [all]] [--proof ID] [--wait SECONDS] [--hook EVENT]
#
# --tests-ran is for a green run whose output is wrongly taken for one without
# tests.
#
# --stop also ends the runs that are still at work: those of the given proof, or
# those of this session in this folder, and --stop all every one.
#
# With --proof every verdict is kept for proof.pl, which numbers the rules. The
# name of a mutant then begins with the number of the rule that it breaks.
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
# What must always hold:
# - Only replace() writes into a file of the project. It writes nothing unless
#   it has just read there exactly what this script has read or written itself,
#   and it has all the bytes to write. Whatever else is there is somebody's
#   work, also when it looks like a write that was cut short.
# - Before the first write the original and the mutant are on the disk, outside
#   the project, with a record of what belongs where.
# - They are deleted, and success is reported, only after the file was read
#   again and is equal to the original.
# In every other case they stay, and the user is told.

use strict;
use warnings;
use Cwd ();
use Digest::MD5 qw(md5_hex);
use Fcntl qw(:flock);
use File::Basename qw(dirname);
use File::Copy ();
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();
use Getopt::Long ();
use IO::Handle ();
use POSIX ();
use Time::HiRes qw(time sleep);

my $umask = umask 077;

my $USAGE = "Usage: mutate.pl --data DIR --file FILE [--proof ID] [--seconds 60] [--build COMMAND] [--tests-ran] -- COMMAND < MUTANTS\n"
	. "       mutate.pl --data DIR --recover [--stop [all]] [--proof ID]\n";
my $BUILD_AGAIN = ' Build again: what was built may still hold a mutant.';
my $WINDOWS = $^O =~ /cygwin|msys/;

# How compilers and loaders say that the code never ran. Some test tools write
# their failures like a compiler, and logs have times like 10:12.
my $NOT_BUILT = qr/\b(?:[Ss]yntax[ ]?[Ee]rrors?|IndentationError|TabError|ImportError|ModuleNotFoundError|ERR_MODULE_NOT_FOUND)\b
	|\berror[ ](?:TS|CS|FS|BC|C|LNK)\d+
	|(?m:^(?:[A-Za-z]:)?[^:\n]*\.[A-Za-z]\w*:\d+(?::\d+)?:[ ](?:fatal[ ])?error:(?![ ](?:-\[|\w+\.\w+[ ]:|Failure\b|in[ ]")))
	|\[(?:build|setup)[ ]failed\]|could[ ]not[ ]compile|[Cc]ompilation[ ](?:failed|error|aborted)|COMPILATION[ ]ERROR
	|[Cc]annot[ ]find[ ](?:symbol|module|package)|undefined[ ]reference[ ]to|Transform[ ]failed|PARSE_ERROR/x;
# How test tools say that they found no test, and that some did run.
my $NO_TESTS = qr/\bno[ ]tests?[ ](?:to[ ]run|ran|found|were[ ]found|files?|is[ ]available|matches|executed)|\b0[ ](?:passing|examples)\b|\b(?:ran|running|executed)[ ]0[ ]tests
	|(?<!failed[ ])(?<!failing[ ])(?<!skipped[ ])(?<!ignored[ ])\btests:?[ ]0\b|\btests[ ]run:[ ]0\b/xi;
my $SOME_TESTS = qr/\b[1-9]\d*[ ](?:tests?|specs?|examples?|passed|passing|assertions?)\b|\b(?:tests|pass|passed|tests[ ]run):?[ ]+[1-9]
	|^ok[ ]+\d+\b|^ok\s+\S+\s+(?:[\d.]+s|\(cached\))(?![^\n]*\[no[ ]tests)/xim;

my %opt = (seconds => 60, wait => 5);
my ($running, $path, $project, $job, @mutants, $original, $tree, $stopped);
my ($green, $changed) = ('', 0);
my $parent = getppid;

exit main() if !caller;

sub main {
	binmode $_ for \*STDIN, \*STDOUT;
	STDOUT->autoflush(1);
	Getopt::Long::Configure('no_auto_abbrev', 'no_ignore_case');
	Getopt::Long::GetOptions(\%opt, 'data=s', 'file=s', 'seconds=i', 'build=s', 'tests-ran', 'recover', 'stop:s', 'hook=s', 'wait=f', 'proof=s') or die $USAGE;
	die $USAGE if !length($opt{data} // '');
	$opt{data} = data($opt{data});
	$SIG{$_} = sub { $stopped = "SIG$_[0]" } for qw(INT TERM HUP);
	return recover_all() if $opt{recover};

	die $USAGE if !length($opt{file} // '') || !@ARGV || $opt{seconds} < 1;
	$path = whole($opt{file});
	$project = project_of(dirname($path));
	@mutants = read_mutants();
	if (defined $opt{proof}) {
		my %is = map { $_->[0] => 1 } rules($opt{proof});
		for (@mutants) {
			($_->{rule}) = $_->{name} =~ /^(P\d+(?:\.\d+)*)(?!\.?\w)/;
			die "Nothing was changed: \"$_->{name}\" does not begin with the number of a rule of this proof (" . join(', ', sort keys %is) . ").\n"
				if !$is{ $_->{rule} // '' };
		}
		my $why = moved(record_of(proof_folder($opt{proof}), 'state'), $project);
		die "Nothing was changed: the proof began $why.\n" if $why;
	}
	die "$opt{file} is one file under several names (hard links), like a package in a shared store. It is not changed.\n"
		if (stat $path)[3] > 1;

	$job = job_of($path);
	# One run at a time in a project, because another one would test this one's
	# mutant, and one for a file. The system frees both when the process ends.
	my @locks = map { locked($_, 2) // die "Another mutation run is at work in this project. Run this one after it.\n" }
		$running . '/' . md5_hex(folded($project)) . '.lock', "$job/lock";
	for my $left (jobs()) {
		my $lock;
		if ($left ne $job) {
			next if folded(record_of($left)->{project} // '') ne folded($project);
			$lock = locked("$left/lock", 2) // die "Another mutation run is at work in this project. Run this one after it.\n";
		}
		my ($done, $words) = recover($left);
		print "$words\n" if $words;
		return 3 if !$done;
	}
	unlink "$job/stop";
	keep("$job/run", fields(path => $path, project => $project, given => $opt{file}, session => $ENV{CLAUDE_CODE_SESSION_ID} // '', proof => $opt{proof} // '', built => $opt{build} // ''));
	$original = read_file($path) // die "Cannot read $opt{file}: $!\n";
	if (defined $opt{proof}) { $tree = tree($project) // die "Nothing was changed: git cannot read the files of $project.\n" }
	my $result = run_all();
	unlink "$job/run";
	return $result;
}

sub run_all {
	if (defined $opt{build}) {
		my ($code, undef, $output) = run_command($opt{build});
		return stop() if $stopped;
		return refuse("The build fails without a mutant ($code)", $output) if $code ne '0';
	}
	my ($code, $seconds, $output) = run_command(@ARGV);
	return stop() if $stopped;
	return refuse('The tests are not green without a mutant (' . ($code eq 'timeout' ? "over $opt{seconds} s" : "exit $code") . ')', $output)
		if $code ne '0';
	return refuse('The command is green, but it looks as if no test ran. If some did, add --tests-ran', $output)
		if !$opt{'tests-ran'} && $output =~ $NO_TESTS && $output !~ $SOME_TESTS;
	$green = $output;
	printf "Without a mutant: green in %.1f s\n%s", $seconds, shown($output, 5);

	my %count;
	for my $mutant (@mutants) {
		return stop() if $stopped;
		my ($text, $where) = apply($mutant);
		my ($verdict, $about, $lines) = defined $text ? () : ('NOT APPLIED', ", $where", '');
		if (!$verdict) {
			record($text);
			my ($put, $why, $part) = replace($path, sub { $_[0] eq $original }, $text, 5);
			if ($put eq 'other') {
				forget($job);
				print "\nStopped: someone else has changed $opt{file} meanwhile. That version stays.\n";
				return build_again(1);
			}
			if ($put eq 'none') { ($verdict, $about, $lines) = ('NOT APPLIED', ", the file cannot be written: $why", '') }
			else {
				# From here to restore nothing is printed: the reader of the output may
				# have left, as head does, and that would end this run.
				$changed = 1;
				my $error = $put eq 'broken' ? "The mutant could not be written: $why" : '';
				if (!$error && !$stopped && !eval { ($verdict, $about, $lines) = judge($mutant); 1 }) { $error = $@ || 'unknown error' }
				my $left = restore($path, $original, $text, $part);
				if ($left) {
					print "\n", not_restored($path, $left, $job), "\n";
					return 3;
				}
				forget($job);
				return stop() if $stopped;
				if ($error) {
					$error =~ s/\s+\z//;
					print "\nStopped: $error\n$opt{file} is byte for byte as it was.\n";
					return build_again(1);
				}
			}
			forget($job) if $put eq 'none';
		}
		$count{$verdict}++;
		keep_verdict($mutant, $verdict) if defined $opt{proof};
		print "\n$mutant->{name}", (defined $text ? " (line $where)" : ''), ": $verdict$about\n$lines";
	}
	print "\n", join(', ', map { "$count{$_} $_" } sort keys %count), '. ';
	if ((read_file($path) // '') ne $original) {
		print "Every mutant was taken out of $opt{file}, but someone else has changed it since. That version stays.\n";
		return build_again(1);
	}
	print "$opt{file} is byte for byte as it was.\n";
	return build_again(0);
}

# The folder of the plugin's data.
sub data {
	my ($dir) = @_;
	$dir =~ s{\\}{/}g if $WINDOWS;
	$running = "$dir/running";
	return $dir;
}

# What belongs to a proof: its rules and the verdicts.
sub proof_folder {
	my ($id) = @_;
	my $folder = $running =~ s/running\z/proofs/r . "/$id";
	die "There is no proof $id.\n" if $id !~ /^\w+\z/ || !-e "$folder/state";
	return $folder;
}

sub rules { return map { [split /\t/, $_, 2] } split /\n/, read_file(proof_folder($_[0]) . '/rules') // '' }

# Keeps a verdict. The file is known by its place in the project and by its
# content, so a change after this makes the verdict void. The tree holds all
# files that the tests have run with.
sub keep_verdict {
	my ($mutant, $verdict) = @_;
	my $place = index($path, "$project/") == 0 ? substr $path, 1 + length $project : $path;
	my @fields = (int time, $mutant->{rule}, $verdict, $place, md5_hex($original), md5_hex("$mutant->{old}\0$mutant->{new}"), $mutant->{name}, $tree, "@ARGV");
	s/[\t\r\n]+/ /g for @fields;
	add(proof_folder($opt{proof}) . '/verdicts', join("\t", @fields) . "\n");
}

# One write at the end of a file, as others may add their lines too.
sub add {
	my ($file, $text) = @_;
	open my $out, '>>:raw', $file or die "Cannot write $file: $!\n";
	write_all($out, $text) == length $text && close $out or die "Cannot write $file: $!\n";
}

# Runs git in a folder. Returns its lines, or nothing when it failed.
sub git {
	my ($dir, @args) = @_;
	# Before the locale changes: it decides how names with other letters are read.
	$dir = native($dir);
	local $ENV{GIT_OPTIONAL_LOCKS} = 0;
	local $ENV{LC_ALL} = 'C';
	open my $saved, '>&', \*STDERR or return;
	open STDERR, '>', File::Spec->devnull or return;
	# What git writes into the repository keeps the rights that it usually gets.
	my $own = umask $umask;
	my $pid = open my $pipe, '-|', 'git', '-C', $dir, '-c', 'core.quotepath=off', @args;
	umask $own;
	open STDERR, '>&', $saved;
	return if !$pid;
	binmode $pipe;
	my @lines = <$pipe>;
	close $pipe;
	return if $?;
	s/\r?\n\z// for @lines;
	return wantarray ? @lines : $lines[0] // '';
}

sub commit { return scalar git($_[0], 'rev-parse', '--verify', '--quiet', "$_[1]^{commit}") }

# The files as they are now, untracked ones included, as a git tree. Works on a
# copy of the index, so what the user has staged stays as it is.
sub tree {
	my ($top) = @_;
	my $index = git($top, 'rev-parse', '--path-format=absolute', '--git-path', 'index') // return undef;
	my $folder = File::Temp->newdir;
	my $copy = "$folder/index";
	if (-e $index) {
		File::Copy::copy($index, $copy);
		# Git compares the times of files with that of the index: a newer copy
		# would hide an edit made in the same second as the last git command.
		my $time = int((stat $index)[9]);
		utime $time, $time, $copy;
	}
	local $ENV{GIT_INDEX_FILE} = native($copy);
	return undef if !defined git($top, 'add', '-A', '.');
	return scalar git($top, 'write-tree');
}

# Why the folder is not as it was when a proof began, or ''. What another
# worktree, branch or commit shows says nothing about this one.
sub moved {
	my ($state, $top) = @_;
	return 'in ' . native($state->{top}) . ', and this is ' . native($top) if folded($top) ne folded($state->{top});
	my $branch = git($top, 'symbolic-ref', '--quiet', '--short', 'HEAD') // '';
	my ($was, $is) = map { length $_ ? "on the branch \"$_\"" : 'without a branch' } $state->{branch}, $branch;
	return "$was, and now $top is $is" if $was ne $is;
	my $head = commit($top, 'HEAD') // '';
	return 'at the commit ' . substr($state->{head}, 0, 10) . ", and now $top is at " . substr($head, 0, 10)
		if ($branch eq '' || $state->{fixed}) && $head ne $state->{head};
	return "at a commit that is not in the branch any more: the history of $top was rewritten"
		if !defined git($top, 'merge-base', '--is-ancestor', $state->{head}, $head);
	return '';
}

sub refuse {
	my ($why, $output) = @_;
	print "$why. Nothing was changed.\n", shown($output, 30);
	return 1;
}

sub stop {
	print "\nStopped by $stopped. $opt{file} is as it was.\n";
	print "Build again: what was built may still hold a mutant.\n" if $changed && defined $opt{build};
	return 130;
}

# What the last build made still holds the last mutant.
sub build_again {
	my ($result) = @_;
	return $result if !$changed || !defined $opt{build};
	my ($code, undef, $output) = eval { run_command($opt{build}) };
	return $result if defined $code && $code eq '0' && !$stopped;
	print "The last build, without a mutant, did not succeed. Build again: what was built may still hold a mutant.\n", shown($output // '', 10);
	return 1;
}

# For the tests.
sub signs { return $NOT_BUILT }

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
	if (!defined $opt{build}) {
		# Tests of a parser may print such words when all is well.
		my %usual = map { $_ => 1 } $green =~ /$NOT_BUILT/g;
		return ('NO BUILD', ' by the look of it, so it proves nothing', shown($output, 20)) if grep { !$usual{$_} } $output =~ /$NOT_BUILT/g;
	}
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
	return (undef, "the output of the green run has \"$mutant->{words}\" too, so these words would prove nothing")
		if $mutant->{words} ne '' && index($green, $mutant->{words}) >= 0;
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
		umask $umask;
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
		# Nobody waits for the result any more.
		$stopped //= 'the end of the program that started it' if getppid != $parent;
		$stopped //= 'a request' if -e "$job/stop";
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
	return real($file);
}

# The one name of a file or folder. In Git Bash the same place can be /tmp/a and
# /c/Users/me/AppData/Local/Temp/a; the way through the name that Windows has
# leads to one of them.
sub real {
	my ($path) = @_;
	$path = native(Cwd::abs_path($path) // return undef) if $WINDOWS;
	return Cwd::abs_path($path);
}

sub project_of { return repository_of($_[0]) // real(Cwd::getcwd()) }

sub repository_of {
	my ($dir) = @_;
	for (; $dir ne dirname($dir); $dir = dirname($dir)) {
		return $dir if -e "$dir/.git";
	}
	return undef;
}

# Names that differ only in case may mean the same file.
sub folded {
	my ($name) = @_;
	utf8::decode($name);
	$name = lc $name;
	utf8::encode($name);
	return $name;
}

# The folder that keeps the copies of a file while it is changed.
sub job_of { return "$running/" . md5_hex(folded($_[0])) }

sub jobs {
	opendir my $list, $running or return;
	return grep { -d } map { "$running/$_" } grep { /^\w{32}\z/ } readdir $list;
}

sub locked {
	my ($file, $seconds) = @_;
	make_path(dirname($file));
	open my $lock, '>>', $file or die "Cannot write $file: $!\n";
	my $until = time + $seconds;
	until (flock $lock, LOCK_EX | LOCK_NB) {
		return undef if time >= $until;
		sleep 0.05;
	}
	return $lock;
}

# The copies come first and the record last, in one step: with a record there
# are whole copies, and without one the file was never touched.
sub record {
	my ($mutant) = @_;
	forget($job);
	keep("$job/original", $original);
	keep("$job/mutant", $mutant);
	keep("$job/record.new", fields(path => $path, project => $project, original => md5_hex($original), mutant => md5_hex($mutant), built => $opt{build} // ''));
	rename "$job/record.new", "$job/record" or die "Cannot write $job/record: $!\n";
	if (open my $folder, '<', $job) { $folder->sync }
	die "The copies in $job are not right. Nothing was changed.\n"
		if (read_file("$job/original") // '') ne $original || (read_file("$job/mutant") // '') ne $mutant || (record_of($job)->{path} // '') ne $path;
}

sub fields {
	my %is = @_;
	return join '', map { "$_=" . $is{$_} =~ s/([%\r\n])/sprintf '%%%02x', ord $1/ger . "\n" } sort keys %is;
}

sub record_of {
	my ($job, $name) = @_;
	return { map { /^(\w+)=(.*)/ ? ($1, $2 =~ s/%(\w\w)/chr hex $1/ger) : () } split /\n/, read_file("$job/" . ($name // 'record')) // '' };
}

# The record first: copies without one mean nothing.
sub forget {
	my ($job) = @_;
	return if -e "$job/record" && !unlink "$job/record";
	unlink map { "$job/$_" } qw(record.new original mutant told);
}

# Ends the work of a run that did not end it itself. Returns whether all is
# well, and what to say.
sub recover {
	my ($job) = @_;
	if (!-e "$job/record") { forget($job); return (1, '') }
	my $is = record_of($job);
	my $file = $is->{path} // return (0, 'NOT RESTORED: ' . native("$job/record") . ' cannot be read. It names a file that may still hold a mutant: the copies beside it show which. '
		. 'Put that file right, and then delete the folder ' . native($job) . '.');
	my $now = read_file($file);
	if (defined $now && md5_hex($now) eq $is->{original}) { forget($job); return (1, '') }
	my %copy = map { $_ => read_file("$job/$_") } qw(original mutant);
	my $why = (grep { !defined $copy{$_} || md5_hex($copy{$_}) ne $is->{$_} } keys %copy)
		? 'its copies cannot be read or are damaged' : restore($file, $copy{original}, $copy{mutant});
	return (0, not_restored($file, $why, $job)) if $why;
	forget($job);
	return (1, 'Restored ' . native($file) . ', which an interrupted mutation run had left changed.'
		. (length($is->{built} // '') ? $BUILD_AGAIN : ''));
}

# What to do about it is for a person: only they know which words are theirs.
sub not_restored {
	my ($file, $why, $job) = @_;
	my ($there, $copies) = map { native($_) } $file, $job;
	return "NOT RESTORED: $there, because $why. It may still hold a mutant.\n"
		. "  What the mutant and the edits changed: git diff --no-index \"$copies/original\" \"$there\"\n"
		. "  What only the edits changed:           git diff --no-index \"$copies/mutant\" \"$there\"\n"
		. "  Take the mutant out of the file and keep the edits. Then delete the folder $copies: until then no mutation run of this plugin starts in this project.";
}

sub recover_all {
	my (@said, $failed);
	my $here = folded(project_of(real(Cwd::getcwd())));
	# Once, because every run that is at work is asked about.
	my $ended = ($opt{hook} // '') eq 'SubagentStop' && defined $opt{stop} ? ended_agent() : undef;
	for my $job (grep { -e "$_/record" || -e "$_/run" } jobs()) {
		my $lock = locked("$job/lock", 0);
		my $run = record_of($job, 'run');
		my $name = native($run->{path} // '?');
		my $near = folded($run->{project} // '') eq $here;
		my $asked = !$lock && defined $opt{stop} && not_needed($run, $near, $ended);
		if ($asked) {
			eval { keep("$job/stop", '') };
			$lock = locked("$job/lock", $opt{wait});
		}
		if (!$lock) {
			push @said, $asked ? "The mutation run on $name was asked to stop and puts the file back when it does."
				: $near ? "A mutation run is still at work on $name. It puts the file back itself. If nobody waits for it, end it with --data \"" . native($opt{data}) . "\" --recover --stop all."
				: "Another mutation run is at work in another folder, on $name. It has nothing to do with this one: leave it alone."
				if $asked || !$opt{hook} || $opt{hook} eq 'SessionStart' && $near;
			next;
		}
		my ($done, $words) = recover($job);
		unlink "$job/run", "$job/stop";
		$words ||= "Stopped the mutation run on $name, for which nobody waited any more. The file is as it was."
			. (length($run->{built} // '') ? $BUILD_AGAIN : '') if $asked;
		$failed = 1 if !$done;
		if ($opt{hook} && !$done) {
			# Many agents may end in a session: once is enough.
			next if $opt{hook} ne 'SessionStart' && -e "$job/told";
			eval { keep("$job/told", '') };
		}
		push @said, $words if $words;
	}
	if (!$opt{hook}) {
		print @said ? join("\n", @said) . "\n" : "There is nothing to restore.\n";
		return $failed ? 3 : 0;
	}
	return 0 if !@said;
	require JSON::PP;
	# Paths are bytes here, and in JSON they are letters.
	# The folder says whose run it was: another plugin may have this script too.
	my $text = 'Mutation run: ' . join "\n", map { utf8::decode($_); $_ } @said, 'Data folder: ' . native($opt{data});
	print JSON::PP->new->utf8->canonical->encode({
		systemMessage => $text,
		# After the end of an agent such words would set it to work again.
		$opt{hook} eq 'SessionStart' ? (hookSpecificOutput => { hookEventName => $opt{hook}, additionalContext => $text }) : (),
	}), "\n";
	return 0;
}

# Whether a run that is at work is to be stopped: it belongs to the given proof,
# or to this session and this folder, because another agent of the session may be
# at work in another worktree. The end of the session or of its turn ends all of
# them. The end of an agent ends its own: its history names the proof, or it
# names this script and the file, and the agent works in the project of the run or
# its history names that folder, as when it went to another worktree by cd.
sub not_needed {
	my ($run, $near, $ended) = @_;
	return 1 if $opt{stop} eq 'all';
	return ($run->{proof} // '') eq $opt{proof} if defined $opt{proof};
	my $session = $ENV{CLAUDE_CODE_SESSION_ID} // '';
	# By hand there is no session. A hook that does not know its own stops nothing.
	return 0 if $session eq '' ? $opt{hook} : ($run->{session} // '') ne $session;
	return $near if !$opt{hook};
	return 1 if $opt{hook} ne 'SubagentStop';
	my ($dir, $history) = @{ $ended // return 0 };
	return index($history, $run->{proof}) >= 0 if length($run->{proof} // '');
	(my $given = $run->{given} // return 0) =~ s/([\\"])/\\$1/g;
	return 0 if index($history, 'mutate.pl') < 0 || index($history, $given) < 0;
	my $project = $run->{project} // '';
	return works_in($dir, $project) || names_folder($history, $project);
}

# Whether the history of an agent names the folder of a project, or a folder
# inside it that belongs to no other repository. The history is JSON, so there a
# backslash of Windows is doubled.
sub names_folder {
	my ($history, $project) = @_;
	return 0 if $project eq '';
	my @names = ($project);
	if ($WINDOWS) {
		my $native = native($project);
		push @names, $native, $native =~ s{^(\w):}{/$1}r;
	}
	utf8::decode($history);
	s{\\\\}{/}g, s{/{2,}}{/}g for $history;
	for my $name (@names) {
		utf8::decode(my $wanted = $name =~ s{/{2,}}{/}gr);
		while ($history =~ /\Q$wanted\E((?:\/[^\/\\"'`\s;&|()<>,:]+)*)/gi) {
			my ($from, $to, $rest) = ($-[0], $+[0], $1);
			# The name ends here: x/shop-2 is not x/shop.
			my $next = substr $history, $to, 2;
			next if $next !~ /^(?:\z|[\/\\"'`\s;&|()<>,:]|\.(?![\w.-]))/ || $rest =~ m{/\.\.(?:/|\z)};
			# Between quotes a blank is part of the name.
			next if $rest eq '' && $next =~ /^\s/ && $from > 1 && substr($history, $from - 2, 2) =~ /\\"|'\z/;
			my ($inside, $other) = ($project, 0);
			for my $part (grep { length } split m{/}, $rest) {
				utf8::encode($part);
				$inside .= "/$part";
				$other ||= -e "$inside/.git";
			}
			return 1 if !$other;
		}
	}
	return 0;
}

# The folder and the history of the agent that has ended, as a hook is told.
sub ended_agent {
	require JSON::PP;
	my $call = eval { JSON::PP->new->utf8->decode(do { local $/; <STDIN> }) } or return undef;
	my ($file, $dir) = map { my $bytes = $_ // return undef; utf8::encode($bytes); $bytes } @$call{qw(agent_transcript_path cwd)};
	return [$dir, read_file($file) // return undef];
}

# Without git a project is the folder where the run was started.
sub works_in {
	my ($dir, $project) = @_;
	$dir =~ s{\\}{/}g if $WINDOWS;
	$dir = real($dir) // return 0;
	my $home = repository_of($dir);
	return folded($project) eq folded($home) if defined $home;
	return index(folded($project) . '/', folded($dir) . '/') == 0;
}

# All of a file or undef, never a part.
sub read_file {
	open my $in, '<:raw', $_[0] or return undef;
	return read_all($in);
}

sub read_all {
	my ($in) = @_;
	my $text = '';
	while (1) {
		my $count = sysread $in, $text, 1_048_576, length $text;
		return undef if !defined $count;
		return $text if !$count;
	}
}

# Returns how many bytes are written: all of them, or fewer after an error.
sub write_all {
	my ($out, $text) = @_;
	my $at = 0;
	while ($at < length $text) { $at += syswrite($out, $text, length($text) - $at, $at) // last }
	return $at;
}

sub keep {
	my ($file, $text) = @_;
	open my $out, '>:raw', $file or die "Cannot write $file: $!\n";
	write_all($out, $text) == length $text or die "Cannot write $file: $!\n";
	$out->sync;
	close $out or die "Cannot write $file: $!\n";
}

# Puts the original in the place of the mutant, or of the part that a write of
# this process has left. Returns why not, or ''.
sub restore {
	my ($file, $original, $mutant, $part) = @_;
	my $until = time + 5;
	my ($put, $why);
	do {
		my $ours = $part;
		($put, $why, $part) = replace($file, sub { $_[0] eq $original || $_[0] eq $mutant || defined $ours && $_[0] eq $ours }, $original, 2);
	} while ($put eq 'broken' && time < $until);
	return 'it is gone from its place, perhaps moved with the mutant in it' if !-e $file;
	return 'it holds neither the original nor the mutant: someone has edited it, or a write was cut short. That stays as it is' if $put eq 'other';
	return "it cannot be written: $why" if $put ne 'done';
	return (read_file($file) // '') eq $original ? '' : 'it is not what was written';
}

# The only way into a file of the project. Writes $new if $ours says yes to what
# is there at this moment. Returns
#   done    it is written and on the disk
#   other   nothing was written, because the file holds something else
#   none    nothing was written, because it could not be opened or read, and why
#   broken  it was written in part, why, and what is there now
# It writes into the same file, so that rights, links and watchers stay.
# Compilers and Python tell versions of a file apart by its time, some in whole
# seconds: two versions never get the same one. That needs a wait, and so the
# look at the content comes after it, with nothing in between.
sub replace {
	my ($file, $ours, $new, $seconds) = @_;
	my $until = time + $seconds;
	my $why = '';
	for (my $wait = 0; ; $wait += 0.05) {
		if ($wait < 2.5 && int(CORE::time()) <= int((stat $file)[9] // 0)) { sleep 0.05; next }
		if (open my $out, '+<:raw', $file) {
			my $now = read_all($out);
			if (defined $now) {
				return ('other', '') if !$ours->($now);
				return ('done', '') if $now eq $new;
				sysseek $out, 0, 0 or return ('none', "$!");
				my $count = write_all($out, $new);
				return ('broken', "$!", substr($new, 0, $count) . (length $now > $count ? substr $now, $count : '')) if $count < length $new || !truncate $out, $count;
				return ('done', '') if $out->sync && close $out;
				return ('broken', "$!", $new);
			}
		}
		# On Windows another program may hold it for a moment.
		$why = "$!";
		return ('none', $why) if time >= $until;
		sleep 0.05;
	}
}

sub native {
	my ($path) = @_;
	return $path if !$WINDOWS;
	open my $pipe, '-|', 'cygpath', '-m', $path or return $path;
	chomp(my $out = <$pipe> // $path);
	return $out;
}

1;
