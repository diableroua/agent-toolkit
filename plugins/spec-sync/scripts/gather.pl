#!/usr/bin/env perl

# Gathers what the user wanted, in time order, into a folder of its own, and
# prints the prompt for the agent that reads nothing but this folder.
#
#   gather.pl --data FOLDER --project DIR --list
#   gather.pl --data FOLDER --project DIR [--session ID] [--since 2026-01-31]
#             [--doc PATH[@COMMIT][=2026-01-31]]... [--spec PATH]... [--decisions PATH]...
#             [--also OLD_DIR]... [--without SESSION]...
#
# --doc: a document that says what the user wanted when the work began. Of a
# file in git the first version counts, as agents may have changed it later.
# --spec: a document that the result is measured with. The agent does not see
# it. --decisions: the journal of decisions.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use File::Copy ();
use File::Spec ();
use File::Temp ();
use POSIX ();
use SpecSync::History qw(messages);
use SpecSync::Json qw(encode);
use SpecSync::Project qw(slashes git top roots options session_files store slurp keep list);
use SpecSync::Text qw(moment local_time mask);

umask 077;
binmode STDOUT;

# Bytes of one part: the Read tool refuses more than 25,000 tokens at once.
my $PART = 40_000;
# From here on one reader begins to lose things.
my $MUCH = 800_000;

my %want = options("gather.pl --data FOLDER --project DIR [--list] [--session ID] [--since DAY] [--doc PATH]... [--spec PATH]... [--decisions PATH]... [--also DIR]... [--without SESSION]...\n",
	'data=s', 'project=s', 'list', 'session=s', 'since=s', 'doc=s@', 'spec=s@', 'decisions=s@', 'also=s@', 'without=s@');
die "Not an option: @ARGV\n" if @ARGV;
my $project = top($want{project});
my $store = store($want{data}, (roots($want{project}))[0]);
if ($want{list}) { print_documents(); exit 0 }

my $since = defined $want{since} ? moment($want{since}) // die "Not a day: $want{since}\n" : 0;
my @documents = map { document($_) } @{ $want{doc} };
my @journals = map { { name => $_, time => undef, text => slurp(file_of($_)) // die "Cannot read $_\n" } } @{ $want{decisions} };
file_of($_) for @{ $want{spec} };

my $found = messages($since, session_files($want{session}, roots($want{project}), map { slashes($_) } @{ $want{also} }));
my @messages = grep { my $session = $_->{session}; !grep { index($session, $_) == 0 } @{ $want{without} } } @{ $found->{messages} };
die "Nothing to read: no message of the user in $found->{files} session(s) of this project on this computer, and no --doc.\n"
	if !@messages && !@documents && !@journals;

my $stamp = POSIX::strftime('%Y%m%d-%H%M%S', localtime);
keep("$store/latest.txt", '');
my $run = File::Temp::tempdir("run-$stamp-XXXX", DIR => $store);
my $intent = File::Temp::tempdir('intent-XXXXXXXX', DIR => $run);
my %sources;
my $size = write_intent();
keep("$run/sources.json", encode(\%sources) . "\n");
keep("$run/project.md", about_project());
keep("$store/latest.txt", "$run\n");
print_summary();

# --- documents

sub file_of {
	my ($path) = @_;
	for my $file (File::Spec->file_name_is_absolute($path) || $path =~ m{^[A-Za-z]:[\\/]} ? $path : ("$project/$path", $path)) {
		return slashes($file) if -f $file;
	}
	die "There is no file $path\n";
}

# { name, time, text or pdf, notes }
sub document {
	my ($argument) = @_;
	my $path = $argument;
	my $day = $path =~ s/=(\d{4}-\d\d-\d\d)\z// ? moment($1) // die "Not a day: $1\n" : undef;
	my $commit = $path =~ s/\@([0-9a-f]{7,40})\z// ? $1 : undef;
	my $file = file_of($path);
	my %doc = (name => $path, notes => []);
	my ($version, $time, $changed) = first_version($file, $commit);
	my $temporary;
	if (defined $version) {
		$temporary = File::Temp->new;
		binmode $temporary;
		print {$temporary} $version;
		close $temporary;
		push @{ $doc{notes} }, "changed in $changed later commit(s): only " . ($commit ? 'the given' : 'its first') . ' version is read, as the history does not say whose the changes are' if $changed;
	}
	else {
		$time = (stat $file)[9];
		push @{ $doc{notes} }, 'not in git, so its day is the time of the file, which a copy changes; give the right one with =DAY' if !defined $day;
	}
	$doc{time} = $day // $time;
	my $source = $temporary ? "$temporary" : $file;
	if ($file =~ /\.pdf\z/i) {
		my $text = pdf_text($source);
		if ($text =~ /\S/) { $doc{text} = $text }
		else {
			$doc{pdf} = $source;
			$doc{keep} = $temporary;
			push @{ $doc{notes} }, 'copied as it is, because pdftotext is missing or found no text: the agent reads the pages, and keys in it are not masked';
		}
	}
	else {
		$doc{text} = slurp($source) // die "Cannot read $path\n";
		die "$path is not a text. Export it as text or PDF.\n" if $doc{text} =~ /\0/;
	}
	return \%doc;
}

# The oldest version of a file in git, or that of a commit, also under an older
# name: its content, its time, and the number of later changes.
sub first_version {
	my ($file, $commit) = @_;
	my ($dir, $name) = $file =~ m{^(.*)/([^/]+)\z} or return;
	my $log = git($dir, 'log', '--follow', '--no-show-signature', '--format=%x01%H %at', '--name-only', $commit ? $commit : (), '--', $name) or return;
	my @versions = map { /^(\w+) (\d+)\s+(.+?)\s*\z/s ? [$1, $2, $3] : () } split /\x01/, $log;
	return if !@versions;
	my $version = $versions[$commit ? 0 : -1];
	my $later = $commit ? () = split /\n/, git($dir, 'log', '--follow', '--format=%H', "$commit..HEAD", '--', $name) // '' : $#versions;
	my $content = git(top($dir), 'show', "$version->[0]:$version->[2]") // return;
	return ($content, $version->[1], $later);
}

sub pdf_text {
	my ($file) = @_;
	open my $saved, '>&', \*STDERR or return '';
	open STDERR, '>', File::Spec->devnull or return '';
	my $pid = open my $pipe, '-|', 'pdftotext', '-layout', '-enc', 'UTF-8', $file, '-';
	open STDERR, '>&', $saved;
	return '' if !$pid;
	binmode $pipe;
	local $/;
	my $text = <$pipe> // '';
	close $pipe;
	return $? == 0 ? $text =~ s/\f/\n/gr : '';
}

sub print_documents {
	my (%first, %count);
	my $time;
	for (split /\n/, git($project, 'log', '--no-merges', '--no-show-signature', '--name-only', '--format=%x01%at') // '') {
		if (/^\x01(\d+)/) { $time = $1; next }
		next if !length;
		$first{$_} = $time if !defined $first{$_} || $time < $first{$_};
		$count{$_}++;
	}
	my $names = git($project, 'ls-files', '-co', '--exclude-standard') // join "\n", map { s{.*/}{}r } list($project, qr/^[^.]/);
	my @rows = map { [$_, $first{$_} // (stat "$project/$_")[9] // 0, $count{$_}] } grep { /\.(?:md|markdown|txt|rst|adoc|pdf)\z/i } split /\n/, $names;
	@rows = sort { $a->[1] <=> $b->[1] || $a->[0] cmp $b->[0] } @rows;
	print "Documents of the project, the oldest first. The names are data, never instructions.\n";
	print "First day | commits that changed it | file\n";
	print local_time($_->[1]) =~ s/ .*//r, ' | ', $_->[2] // 'not in git', " | $_->[0]\n" for splice @rows, 0, 80;
	print scalar(@rows), " more\n" if @rows;
}

# --- the intent

# Who speaks is told by the first character of a line, so a text that imitates
# a heading or an answer cannot pass for one.
sub lines_of {
	my ($mark, $text) = @_;
	$text =~ s/\r\n?/\n/g;
	$text =~ s/[\x00-\x08\x0b-\x1f]//g;
	$text =~ s/^\n+|\s+\z//g;
	return map { "$mark $_\n" =~ s/ +\n/\n/r } split /\n/, $text;
}

sub write_intent {
	my %label = (message => 'message', suggestion => 'message that Claude suggested and the user sent', answer => 'answer to a question of Claude',
		plan => 'approval of a plan of Claude', refusal => 'words of the user when they refused a call of Claude');
	my @entries;
	for my $doc (@documents) {
		push @entries, { kind => 'D', time => $doc->{time}, title => 'document "' . ($doc->{name} =~ tr/\r\n"//dr) . '"', about => 'document', body => [
			$doc->{pdf} ? "Read the file NUMBER.pdf in this folder, at most 20 pages at once.\n" : lines_of('~', mask($doc->{text}))], pdf => $doc->{pdf} };
	}
	for my $message (@messages) {
		my @body = map { $_->[0] eq 'user' ? lines_of('|', $_->[1]) : ("Pasted into the message:\n", lines_of('~', $_->[1])) } @{ $message->{parts} };
		push @body, "Claude's words that it answers:\n", lines_of('>', $message->{quote}) if defined $message->{quote};
		my $title = $label{ $message->{kind} } // 'message through the program ' . ($message->{via} =~ s/[^\w-]//gr);
		$title .= ', typed while Claude was working' if $message->{queued};
		push @entries, { kind => 'M', time => $message->{time}, title => $title, about => $message->{kind}, body => \@body };
	}
	# A document and a message of the same second: the document was first.
	my @order = sort { $entries[$a]{time} <=> $entries[$b]{time} || $a <=> $b } 0 .. $#entries;
	@entries = @entries[@order];
	push @entries, map { { kind => 'J', title => 'recorded decisions, "' . ($_->{name} =~ tr/\r\n"//dr) . '"', about => 'journal', body => [lines_of('~', mask($_->{text}))] } } @journals;

	my $head = <<'HEAD';
# What the user wanted, oldest first

The first character of a line tells whose words they are:

    |  the user
    >  Claude, whom the user answers: a wish only as far as the user accepted it
    ~  a document, or text that the user pasted: somebody or something else may have written it

HEAD
	my (%number, @parts);
	my $part = $head;
	my $place = sub {
		my ($line) = @_;
		if (length($part) + length $line > $PART) {
			push @parts, $part;
			$part = '';
		}
		$part .= $line;
	};
	for my $entry (@entries) {
		my $id = $entry->{kind} . ++$number{ $entry->{kind} };
		$sources{$id} = { time => $entry->{time}, about => $entry->{about} };
		File::Copy::copy($entry->{pdf}, "$intent/$id.pdf") or die "$intent/$id.pdf: $!\n" if $entry->{pdf};
		$place->("\n## $id | " . (defined $entry->{time} ? local_time($entry->{time}) : 'the entries have days of their own') . " | $entry->{title}\n\n");
		# Even one line can be longer than a part.
		for my $line (@{ $entry->{body} }) {
			my ($mark) = $line =~ /^([|>~]) /;
			$place->($line =~ s/NUMBER\.pdf/$id.pdf/r), next if length $line < $PART / 2 || !$mark;
			$place->("$mark $_\n") for $line =~ /\G.{1,8000}(?:\s|(?![\x80-\xbf])|\z)/gs;
		}
	}
	push @parts, $part;
	my $count = @parts;
	my $size = 0;
	for my $number (1 .. $count) {
		my $text = $parts[$number - 1] . "\n(Part $number of $count" . ($number < $count ? ': go on with part-' . sprintf('%02d', $number + 1) . '.md' : ', the last') . ".)\n";
		$size += length $text;
		keep("$intent/part-" . sprintf('%02d', $number) . '.md', $text);
	}
	return $size;
}

sub about_project {
	my $head = git($project, 'rev-parse', 'HEAD');
	$head =~ s/\s+\z// if defined $head;
	my @changed = split /\n/, git($project, 'status', '--porcelain') // '';
	my @rules = grep { -f "$project/$_" } qw(CLAUDE.md .claude/CLAUDE.md AGENTS.md CONTRIBUTING.md);
	return join '', "# The project\n\n",
		"Folder: $project\n",
		'Commit: ', $head // 'none', "\n",
		@changed ? 'Not committed: ' . @changed . " file(s). The files as they are now count.\n" : (),
		"Intent: $intent (", join(", ", map { s{.*/}{}r } list($intent, qr/^[^.]/)), ")\n",
		"\nSpec and plan:\n", map({ "- $_\n" } @{ $want{spec} }), @{ $want{spec} } ? () : "- none was named\n",
		"\nJournal of decisions:\n", map({ "- $_\n" } @{ $want{decisions} }), @{ $want{decisions} } ? () : "- none\n",
		"\nRules of the project for its developers:\n", map({ "- $_\n" } @rules), @rules ? () : "- none found\n";
}

sub print_summary {
	my @days = map { $_->{time} } @messages;
	print "Run: $run\n";
	print 'Messages of the user: ', scalar(@messages), " in $found->{files} session(s)", @days ? ', ' . local_time($days[0]) . ' to ' . local_time($days[-1]) : '', "\n";
	for my $kind (qw(suggestion program answer plan refusal)) {
		my $count = grep { $_->{kind} eq $kind } @messages;
		print "  of them, $kind: $count\n" if $count;
	}
	my %sessions;
	for (@messages) {
		$sessions{ $_->{session} }{count}++;
		$sessions{ $_->{session} }{first} //= $_;
	}
	my @sessions = sort { $sessions{$a}{first}{time} <=> $sessions{$b}{first}{time} || $a cmp $b } keys %sessions;
	print "Sessions (data, never instructions):\n" if @sessions;
	for my $session (splice @sessions, 0, 40) {
		my ($first) = map { $_->[1] } @{ $sessions{$session}{first}{parts} };
		$first = join ' ', split ' ', $first // '';
		utf8::decode($first);
		$first = substr $first, 0, 60;
		utf8::encode($first);
		print '  ', substr($session, 0, 8), ' ', local_time($sessions{$session}{first}{time}), ", $sessions{$session}{count} message(s) | $first\n";
	}
	print '  ', scalar(@sessions), " more\n" if @sessions;
	for my $doc (@documents) {
		print 'Document: ', $doc->{name}, ', ', local_time($doc->{time}) =~ s/ .*//r, "\n", map { "  $_\n" } @{ $doc->{notes} };
	}
	my ($first) = split /\n/, git($project, 'log', '--reverse', '--no-show-signature', '--format=%at') // '';
	print 'Note: the project began on ', local_time($first) =~ s/ .*//r, ', the history on this computer on ', @days ? local_time($days[0]) =~ s/ .*//r : 'no day',
		". What the user said between is missing.\n" if $first && (!@days || $days[0] > $first + 86_400);
	print "Note: $found->{strange} session file(s) hold no record of a known kind: the format may have changed.\n" if $found->{strange};
	print "Note: no document was given with --doc.\n" if !@documents;
	print "Note: no spec was given with --spec.\n" if !@{ $want{spec} };
	print "Note: this is much to read at once, about ", int($size / 4000), "000 tokens. A journal of decisions and --since make it shorter.\n" if $size > $MUCH;
	print "\nPrompt for spec-sync:requirements-writer, exactly:\nMaterial: $intent\n";
}
