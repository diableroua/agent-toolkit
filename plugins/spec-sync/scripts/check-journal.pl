#!/usr/bin/env perl

# Looks at a journal of decisions before it is committed: a repository may be
# public, so it must not repeat private messages or hold keys.
#
#   check-journal.pl --data FOLDER --project DIR [--run RUN] FILE
#
# The form of the entries is checked only where the file uses the default one,
# "## 2026-01-31 Title" with the lines What, Why and Replaces.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use SpecSync::Project qw(roots options store own_run slurp list);
use SpecSync::Text qw(mask moment);

binmode STDOUT;

# So many words in a row do not repeat by chance.
my $ROW = 8;

my %want = options("check-journal.pl --data FOLDER --project DIR [--run RUN] FILE\n", 'data=s', 'project=s', 'run=s');
my $store = store($want{data}, (roots($want{project}))[0]);
my ($run) = own_run($want{run} // (slurp("$store/latest.txt") // '') =~ s/\s+\z//r) or die "There is no run. Start with gather.pl.\n";
die "Name one file.\n" if @ARGV != 1;
my $journal = slurp($ARGV[0]) // slurp("$want{project}/$ARGV[0]") // die "Cannot read $ARGV[0]\n";
$journal =~ s/\r\n/\n/g;
my @problems;

# The words of the user and of Claude, the answers of this run too. Documents
# of the project are public or not together with the journal.
my %said;
for my $part (grep { m{/part-\d+\.md\z} } map { list($_, qr/\.md\z/) } list($run, qr/^intent-/)) {
	my @words;
	for (split /\n/, slurp($part) // '') {
		if (/^[|>] ?(.*)/) { push @words, words($1) }
		elsif (/^## /) { remember(splice @words) }
	}
	remember(@words);
}
remember(words(slurp("$run/answers.md") // ''));

sub words { my ($text) = @_; utf8::decode($text); return map { lc } $text =~ /[\w'\x{2019}]+/g }

sub remember {
	my @words = @_;
	$said{ join ' ', @words[$_ .. $_ + $ROW - 1] } = 1 for 0 .. @words - $ROW;
}

my @lines = split /\n/, $journal;
my (@words, @from);
for my $number (1 .. @lines) {
	my @here = words($lines[$number - 1]);
	push @words, @here;
	push @from, ($number) x @here;
	push @problems, "line $number holds something that looks like a key or a password" if mask($lines[$number - 1]) ne $lines[$number - 1];
	push @problems, "line $number names a home folder" if $lines[$number - 1] =~ m{(?:/Users/|/home/|[A-Za-z]:\\+Users\\+)\w};
}
my $last = -$ROW;
for my $start (0 .. @words - $ROW) {
	next if !$said{ join ' ', @words[$start .. $start + $ROW - 1] };
	push @problems, "line $from[$start] repeats a private message word for word: say it in your own words" if $start >= $last + $ROW;
	$last = $start;
}

my @entries = $journal =~ /^(## \d{4}-\d\d-\d\d\b.*?)(?=^## |\z)/msg;
for my $entry (@entries) {
	my ($title, $day) = $entry =~ /^## ((\S+).*)/;
	push @problems, "\"$title\" has no such day" if !defined moment($day);
	push @problems, map { "\"$title\" has no line \"$_:\"" } grep { $entry !~ /^\W*$_:\W*\s*\S/m } qw(What Why Replaces);
}
print @entries ? 'Entries in the default form: ' . @entries . "\n" : "No entry has the default form, so the form was not checked.\n";
print "$_\n" for @problems;
print @problems ? "Problems: " . @problems . "\n" : "No problem found. Names of people and other private facts are for you to look for.\n";
exit(@problems ? 1 : 0);
