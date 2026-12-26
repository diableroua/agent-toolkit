#!/usr/bin/env perl

# Looks at documents before they are committed: a repository may be public, so
# they must not repeat private messages, pasted text or documents that are not
# in the repository, nor hold keys.
#
#   check-private.pl --data FOLDER --project DIR [--run RUN] FILE...
#
# Of a file in git only the lines that were changed since the last commit are
# judged, or all if there are none. In a journal of the default form, entries
# "## 2026-01-31 Title" with the lines What, Why and Replaces, the form is
# checked too.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use SpecSync::Json qw(decode);
use SpecSync::Project qw(git roots top options store own_run slurp list real_path);
use SpecSync::Text qw(mask moment);

binmode STDOUT;

# So many words in a row do not repeat by chance.
my $ROW = 8;

my %want = options("check-private.pl --data FOLDER --project DIR [--run RUN] FILE...\n", 'data=s', 'project=s', 'run=s');
my $project = top($want{project});
my $store = store($want{data}, (roots($want{project}))[0]);
my ($run) = own_run($want{run} // (slurp("$store/latest.txt") // '') =~ s/\s+\z//r);
die "There is no such run.\n" if defined $want{run} && !defined $run;
die "Name the files.\n" if !@ARGV;
my $sources = defined $run && eval { decode(slurp("$run/sources.json")) } || {};

my $found = 0;
for my $name (@ARGV) {
	my ($file) = grep { -f } "$project/$name", $name or die "Cannot read $name\n";
	my ($note, @problems) = look_at($file);
	print "$name: $note\n", map { "$name: $_\n" } @problems;
	$found += @problems;
}
print "There is no run of the comparison, so only keys and home folders were looked for.\n" if !defined $run;
print $found ? "Problems: $found\n" : "No problem found. Names of people and other private facts are for you to look for.\n";
exit($found ? 1 : 0);

sub look_at {
	my ($file) = @_;
	my @lines = split /\n/, slurp($file) =~ s/\r\n/\n/gr;
	my $changed = changed_lines($file);
	my $said = private_words($file);
	my (@problems, @words, @from);
	for my $number (1 .. @lines) {
		my @here = words($lines[$number - 1]);
		push @words, @here;
		push @from, ($number) x @here;
		next if $changed && !$changed->{$number};
		push @problems, "line $number holds something that looks like a key or a password" if mask($lines[$number - 1]) ne $lines[$number - 1];
		push @problems, "line $number names a home folder" if $lines[$number - 1] =~ m{(?:/Users/|/home/|[A-Za-z]:\\+Users\\+)\w};
	}
	my $last = -$ROW;
	for my $start (0 .. @words - $ROW) {
		my $end = $start + $ROW - 1;
		next if !$said->{ join ' ', @words[$start .. $end] } || $changed && !grep { $changed->{$_} } @from[$start .. $end];
		push @problems, "line $from[$start] repeats a private message or document word for word: say it in your own words" if $start >= $last + $ROW;
		$last = $start;
	}

	my @entries = join("\n", @lines, '') =~ /^(## \d{4}-\d\d-\d\d\b.*?)(?=^## |\z)/msg;
	for my $entry (@entries) {
		my ($title, $day) = $entry =~ /^## ((\S+).*)/;
		push @problems, "\"$title\" has no such day" if !defined moment($day);
		push @problems, map { "\"$title\" has no line \"$_:\"" } grep { $entry !~ /^\W*$_:\W*\s*\S/m } qw(What Why Replaces);
	}
	my $note = $changed ? keys(%$changed) . ' changed line(s) looked at' : 'all lines looked at';
	return ($note . (@entries ? ', ' . @entries . ' entries in the default form' : ''), @problems);
}

# The numbers of the lines that differ from the last commit, or nothing.
sub changed_lines {
	my ($file) = @_;
	my ($dir, $name) = $file =~ m{^(.*)/([^/]+)\z} ? ($1, $2) : ('.', $file);
	return if !defined git($dir, 'ls-files', '--error-unmatch', '--', $name);
	my $diff = git($dir, 'diff', '--unified=0', '--no-color', '--no-ext-diff', 'HEAD', '--', $name) // return;
	my %changed;
	while ($diff =~ /^@@ -\S+ \+(\d+)(?:,(\d+))? @@/mg) { $changed{$_} = 1 for $1 .. $1 + ($2 // 1) - 1 }
	return %changed ? \%changed : undef;
}

# The words of the user and of Claude, what was pasted, documents that are not
# in the repository, and the answers of this run, as rows of words. Not the
# file itself, when it was one of the documents.
sub private_words {
	my ($file) = @_;
	return {} if !defined $run;
	my %said;
	my $remember = sub { $said{ join ' ', @_[$_ .. $_ + $ROW - 1] } = 1 for 0 .. @_ - $ROW };
	my ($counts, $mark, @words) = (0, '');
	for my $part (grep { m{/part-\d+\.md\z} } map { list($_, qr/\.md\z/) } list($run, qr/^intent-/)) {
		for (split /\n/, slurp($part) // '') {
			if (my ($id) = /^## ([DMJ]\d+) \|/) {
				my $source = $sources->{$id} || {};
				$counts = $id =~ /^M/ || $source->{private} && real_path($source->{file} // '') ne real_path($file);
			}
			my ($now, $text) = /^([|>~]) ?(.*)/ ? ($1, $2) : ('', '');
			$remember->(splice @words) if $now ne $mark;
			$mark = $now;
			push @words, words($text) if $counts;
		}
	}
	$remember->(@words);
	$remember->(words(slurp("$run/answers.md") // ''));
	return \%said;
}

sub words { my ($text) = @_; utf8::decode($text); return map { lc } $text =~ /[\w'\x{2019}]+/g }
