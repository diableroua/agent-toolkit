#!/usr/bin/env perl

# Keeps a finished retro in the plugin's data folder.
#
#   save.pl --data FOLDER --project DIR             reads the retro
#   save.pl --data FOLDER --project DIR --decision  reads what the user decided
#
# Texts come on standard input, because the shell changes them in an argument.
# A retro begins with these lines, then an empty one, then the report:
#
#   Experiment: WHAT, or none
#   Measure: NAME       a number of the summary, or how to find another one
#   Value: NOW          only for a measure that is no number of the summary
#
# The period ends where the last measure.pl ended.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use AgentRetro::Project qw(options roots store load keep create retros);
use AgentRetro::Text qw(mask name);

my %want = options("save.pl --data FOLDER --project DIR [--decision] < TEXT\n", 'data=s', 'project=s', 'decision');
die "Usage: save.pl --data FOLDER --project DIR [--decision] < TEXT\n" if @ARGV || !$want{data};
my $store = store($want{data}, (roots($want{project}))[0]);
binmode STDIN;
my $text = do { local $/; <STDIN> } // '';
$text =~ s/\r\n/\n/g;
die "There is no text on standard input.\n" if $text !~ /\S/;

if ($want{decision}) {
	my ($last) = sort { $b->{at} <=> $a->{at} || $b->{name} cmp $a->{name} } retros($store) or die "There is no retro yet.\n";
	$text =~ s/\s+\z//;
	keep("$store/decisions/$last->{name}.json", { text => mask($text) });
	print "Noted.\n";
	exit 0;
}

my $retro = load("$store/pending.json");
die "Run measure.pl first.\n" if !$retro->{until};
my ($head, $report) = $text =~ /\A((?:(?:Experiment|Measure|Value):[^\n]*\n)+)\s*\n(.*)\z/s;
my %head = ($head // '') =~ /^(\w+):[ \t]*(.*?)[ \t]*$/mg;
die "The text begins with the line \"Experiment: WHAT\" or \"Experiment: none\"; then an empty line and the report.\n"
	if !length($head{Experiment} // '') || $report !~ /\S/;
if ($head{Experiment} ne 'none') {
	my $measure = $head{Measure} // '';
	$measure =~ tr/`//d;
	die "An experiment needs the line \"Measure: NAME\".\n" if $measure eq '';
	my $value = $head{Value} // $retro->{numbers}{$measure}
		// die "The summary has no known number called $measure: give its present value in a line \"Value: NOW\".\n";
	$retro->{experiment} = { what => mask($head{Experiment}), measure => mask($measure), value => mask($value) };
}

# Two sessions can save at once: a measurement has one name, so one of them can
# make its file.
my $name = delete $retro->{name};
$retro->{at} = time;
$retro->{report} = "$store/reports/$name.md";
create("$store/retros/$name.json", $retro) or die "This retro is already saved, or cannot be: $store/retros/$name.json\n";
unlink "$store/pending.json";
create($retro->{report}, mask($report)) or die "Cannot write $retro->{report}: $!\n";
print "Report: $retro->{report}\n";
