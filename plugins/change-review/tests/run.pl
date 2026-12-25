#!/usr/bin/env perl

# Runs every test file at once and shows the output of those that failed.
# (The prove of Git for Windows lacks its own modules.)

use strict;
use warnings;
use FindBin ();

my %output;
for my $file (glob "'$FindBin::Bin/*.t'") {
	open $output{$file}, '-|', "\"$^X\" \"$file\" 2>&1" or die $!;
}
my $failed = 0;
for my $file (sort keys %output) {
	local $/;
	my $pipe = $output{$file};
	my $text = <$pipe> // '';
	close $pipe;
	(my $name = $file) =~ s{.*/}{};
	my $count = () = $text =~ /^\s*(?:not )?ok /mg;
	print $? ? "FAILED $name\n$text\n" : "ok     $name ($count checks)\n";
	$failed ||= $?;
}
exit($failed ? 1 : 0);
