#!/usr/bin/env perl

# Checks what a script can check in documentation: that the files, lines, names
# and headings it refers to exist, and that it names the commit it describes.
#
#   check-doc.pl --data FOLDER --project DIR FILE...
#
# References are links, [text](../src/price.js#L10) or [text](decisions.md#heading),
# and paths in backticks, `src/price.js`, `src/price.js:10`, `src/price.js` (`total`).
# The last one needs the word in the file. A path in backticks begins at the
# root of the project or at the folder of the document. In a pattern such as
# `src/*.js` the folder before the first sign of a pattern is checked.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use SpecSync::Project qw(slashes git top options slurp);

binmode STDOUT;

my %want = options("check-doc.pl --data FOLDER --project DIR FILE...\n", 'data=s', 'project=s');
my $project = top($want{project});
die "Name the documentation.\n" if !@ARGV;
my ($count, @problems, %used) = (0);

for my $name (@ARGV) {
	my $path = slashes($name);
	$path =~ s{^\Q$project\E/}{}i;
	my $text = slurp("$project/$path") // die "Cannot read $name\n";
	my $dir = $path =~ m{^(.*)/} ? $1 : '';
	# Examples of commands and output are no references.
	$text =~ s{^([ \t]*)(```+|~~~+).*?^\1\2[ \t]*$}{ $& =~ tr/\n//cdr }gmse;
	my @lines = split /\n/, $text;
	for my $number (1 .. @lines) {
		my $line = $lines[$number - 1];
		my $problem = sub { push @problems, "$path:$number: $_[0]" };
		while ($line =~ /\]\(<?([^()\s<>]+)>?(?:\s+"[^"]*")?\)/g) {
			my $target = $1;
			next if $target =~ m{^(?:[a-z][a-z+.-]+:|//)}i;
			my ($file, $anchor) = $target =~ /^([^#]*)(?:#(.*))?\z/;
			s/%([0-9a-fA-F]{2})/chr hex $1/ge for grep { defined } $file, $anchor;
			$count++;
			my $full = $file eq '' ? $path : clean($file =~ m{^/} ? $file : "$dir/$file");
			if (!defined $full || !-e "$project/$full") { $problem->("there is no $file"); next }
			$used{$full} = 1;
			next if !defined $anchor || $anchor eq '';
			if ($anchor =~ /^L(\d+)(?:C\d+)?(?:-L?(\d+))?/) { $problem->("$full has no line " . ($2 // $1)) if ($2 // $1) > length_of($full) }
			elsif ($full =~ /\.(?:md|markdown)\z/i) { $problem->("$full has no heading #$anchor") if !headings($full)->{ lc $anchor } }
		}
		while ($line =~ /`([^`\s]+)`(?:\s*\(`([^`]+)`\))?/g) {
			my ($token, $word) = (slashes($1), $2);
			$token =~ s{^((?:[^/*<\{]+/)+)[^/*<\{]*[*<\{].*}{$1};
			my ($file, $at, $to) = $token =~ m{^(?:\./)?([\w.\@+\x80-\xff-]+(?:/[\w.\@+\[\]\x80-\xff-]+)*/?)(?::(\d+)(?:-(\d+))?)?\z} or next;
			my ($full) = grep { defined && -e "$project/$_" } map { clean($_) } $file, "$dir/$file";
			my $sure = defined $at || $file =~ m{/\z} || $file =~ /\.\w+\z/ && ($file =~ m{/} || defined $word);
			next if !$sure && (!defined $full && !looks_like_path($file) || $file !~ m{/} && !defined $word);
			$count++;
			if (!defined $full) {
				# What the program writes when it runs is usually ignored by git.
				$problem->("there is no $file (right only if " . ($sure ? '' : 'it is no path or ') . 'the program creates it)') if !defined git($project, 'check-ignore', '-q', $file);
				next;
			}
			$used{$full} = 1;
			$problem->("$full has no line " . ($to // $at)) if defined $at && ($to // $at) > length_of($full);
			$problem->("$full does not hold \"$word\"") if defined $word && -f "$project/$full" && !holds(slurp("$project/$full"), $word =~ s/\(.*//r);
		}
	}
	commit_of($path, $text);
}

# Whether words with a slash between them and without an ending can be a path:
# not "n/a", "text/html", "@scope/package", a date or a branch.
sub looks_like_path {
	my ($text) = @_;
	return 0 if $text !~ m{/} || $text =~ m{^(?:application|audio|font|image|message|model|multipart|text|video|origin|refs)/|^\@|(?:^|/).(?:/|\z)} || $text !~ m{^[^/]*[^\W\d]};
	return !defined git($project, 'rev-parse', '--verify', '--quiet', $text);
}

# Whether a text has a name as a whole word, so not "total" in "subtotal".
sub holds {
	my ($text, $word) = @_;
	my ($before, $after) = ($word =~ /^[\w\$]/ ? qr/(?<![\w\$])/ : qr//, $word =~ /[\w\$]\z/ ? qr/(?![\w\$])/ : qr//);
	return $text =~ /$before\Q$word\E$after/;
}

# A path without its dots, or undef when it leaves the project.
sub clean {
	my @parts;
	for (grep { length && $_ ne '.' } split m{/}, $_[0]) {
		if ($_ ne '..') { push @parts, $_ }
		elsif (!@parts) { return undef }
		else { pop @parts }
	}
	return join '/', @parts;
}

sub length_of { my $text = slurp("$project/$_[0]") // ''; return ($text =~ tr/\n//) + ($text =~ /[^\n]\z/ ? 1 : 0) }

# The anchors that GitHub gives to the headings of a file.
sub headings {
	my ($file) = @_;
	my (%anchors, %count);
	utf8::decode(my $text = slurp("$project/$file") // '');
	while ($text =~ /^#{1,6}\s+(.+?)\s*#*\s*$/mg) {
		my $anchor = lc $1;
		$anchor =~ s/\[([^\]]*)\]\([^)]*\)/$1/g;
		$anchor =~ s/[^\w\- ]//g;
		$anchor =~ s/ /-/g;
		my $again = $count{$anchor}++;
		$anchor .= "-$again" if $again;
		utf8::encode($anchor);
		$anchors{$anchor} = 1;
	}
	return \%anchors;
}

sub commit_of {
	my ($path, $text) = @_;
	my ($commit) = $text =~ /\bcommit\W{1,3}([0-9a-f]{7,40})\b/i;
	if (!defined $commit) { push @problems, "$path: names no commit that it describes, as in \"commit `1a2b3c4`\""; return }
	if (!defined git($project, 'rev-parse', '--verify', '--quiet', "$commit^{commit}")) { push @problems, "$path: there is no commit $commit"; return }
	my %changed = map { $_ => 1 } split /\n/, git($project, 'diff', '--name-only', $commit, '--') // '';
	# Documents are often corrected together; the commit is about the code.
	my @old = grep { !/\.(?:md|markdown)\z/i && $changed{$_} } sort keys %used;
	push @problems, "$path: changed since commit $commit: " . join ', ', @old if @old;
}

print "References checked: $count\n", map { "$_\n" } @problems;
print @problems ? 'Problems: ' . @problems . "\n" : "No problem found. Whether the sentences are true is for you to check.\n";
exit(@problems ? 1 : 0);
