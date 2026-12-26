#!/usr/bin/env perl

# Keeps a finished retro in the plugin's data folder.
#
#   save.pl --data FOLDER --project DIR [--experiment WHAT --measure NAME [--value NOW]] < report.md
#   save.pl --data FOLDER --project DIR --decision TEXT
#
# The period ends where the last measure.pl ended. NAME is a number of its
# summary, whose value is taken from there; for any other measure --value is
# needed. The second form notes what the user decided about the experiment.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use Getopt::Long ();
use AgentRetro::Project qw(roots store load keep);
use AgentRetro::Text qw(mask);

my %want;
Getopt::Long::GetOptions(\%want, 'data=s', 'project=s', 'experiment=s', 'measure=s', 'value=s', 'decision=s')
	&& !@ARGV && $want{data} && $want{project} && !$want{experiment} == !$want{measure}
	or die "Usage: save.pl --data FOLDER --project DIR [--experiment WHAT --measure NAME [--value NOW]] < report.md\n"
	. "       save.pl --data FOLDER --project DIR --decision TEXT\n";
my $store = store($want{data}, (roots($want{project}))[0]);
my $state = load("$store/state.json");

if (defined $want{decision}) {
	my ($last) = sort { $b->{at} <=> $a->{at} } @{ $state->{retros} || [] } or die "There is no retro yet.\n";
	$last->{decision} = mask($want{decision});
	keep("$store/state.json", $state);
	print "Noted.\n";
	exit 0;
}

my $retro = load("$store/pending.json");
die "Run measure.pl first.\n" if !$retro->{until};
binmode STDIN;
my $report = do { local $/; <STDIN> } // '';
die "The report on standard input is empty.\n" if $report !~ /\S/;
if ($want{experiment}) {
	my $value = $want{value} // $retro->{numbers}{ $want{measure} }
		// die "The summary has no number called $want{measure}: give its present value with --value.\n";
	$retro->{experiment} = { what => mask($want{experiment}), measure => mask($want{measure}), value => mask($value) };
}
my @now = localtime;
$retro->{at} = time;
$retro->{report} = sprintf '%s/reports/%04d-%02d-%02d-%02d%02d%02d.md', $store, $now[5] + 1900, $now[4] + 1, @now[3, 2, 1, 0];
keep($retro->{report}, mask($report));
# The next period begins where the latest one ended, also after a look at an
# older time.
$state->{retros} = [sort { $a->{until} <=> $b->{until} } @{ $state->{retros} || [] }, $retro];
delete $state->{suggested};
keep("$store/state.json", $state);
unlink "$store/pending.json";
print "Report: $retro->{report}\n";
