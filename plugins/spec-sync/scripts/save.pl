#!/usr/bin/env perl

# Keeps a text of the main session in the folder of a run, with keys and
# passwords masked: what the checks gave, the differences as they were shown,
# and what the user answered.
#
#   save.pl --data FOLDER --project DIR [--run RUN] --as checks|differences|answers < TEXT
#
# Texts come on standard input, because the shell changes them in an argument.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use SpecSync::Project qw(roots options store own_run slurp keep);
use SpecSync::Text qw(mask);

umask 077;
my $usage = "save.pl --data FOLDER --project DIR [--run RUN] --as checks|differences|answers < TEXT\n";
my %want = options($usage, 'data=s', 'project=s', 'run=s', 'as=s');
die "Usage: $usage" if @ARGV || ($want{as} // '') !~ /^(?:checks|differences|answers)\z/;
my $store = store($want{data}, (roots($want{project}))[0]);
my ($run) = own_run($want{run} // (slurp("$store/latest.txt") // '') =~ s/\s+\z//r) or die "There is no run. Start with gather.pl.\n";
binmode STDIN;
my $text = do { local $/; <STDIN> } // '';
die "There is no text on standard input.\n" if $text !~ /\S/;
$text =~ s/\r\n/\n/g;
my $file = "$run/$want{as}.md";
# Later answers are added, as a user decides in several messages.
my $before = $want{as} eq 'differences' ? undef : slurp($file);
keep($file, (defined $before ? "$before\n" : '') . mask($text));
print "Saved: $file\n";
