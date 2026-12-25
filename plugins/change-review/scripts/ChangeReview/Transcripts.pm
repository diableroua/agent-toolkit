package ChangeReview::Transcripts;

# Finds what the user wrote in Claude Code's session transcripts.
#
# The format is not documented and changes between versions, so nothing here
# may die: a record that is not understood is skipped, and the caller is told
# when a file holds no record of the expected kind.

use strict;
use warnings;
use Time::Local ();
use ChangeReview::Git qw(git lines native slashes);

my $LONGEST = 20_000;

# Text that Claude Code writes in the user's name when the record itself does
# not say where it came from.
my $GENERATED = qr/^\s*(?:
	<(?:task-notification|system-reminder|local-command-\w+|bash-(?:input|stdout|stderr)
		|teammate-message|agent-message|cross-session-message|user-prompt-submit-hook
		|artifact-content-authored-by-others)\b
	|\[Request\ interrupted\ by\ user
	|This\ session\ is\ being\ continued\ from\ a\ previous\ conversation
	|Caveat:\ The\ messages\ below\ were\ generated
)/x;

sub epoch {
	my ($iso) = @_;
	return undef if ($iso // '') !~ /^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)/;
	return eval { Time::Local::timegm($6, $5, $4, $3, $2 - 1, $1) };
}

sub config_dir {
	return slashes($ENV{CLAUDE_CONFIG_DIR}) if $ENV{CLAUDE_CONFIG_DIR};
	return slashes($ENV{HOME} || $ENV{USERPROFILE} || '') . '/.claude';
}

sub same_case { return $^O =~ /cygwin|msys|MSWin|darwin/ ? lc $_[0] : $_[0] }

sub inside {
	my ($path, $root) = map { same_case(slashes($_)) } @_;
	$root =~ s{/+\z}{};
	return $path eq $root || index($path, "$root/") == 0;
}

# Folders are named after the directory the session started in, with every
# other character replaced by a dash. Two directories can share a name, so the
# directory written in the file decides.
sub session_files {
	my ($repo, $session) = @_;
	my $projects = config_dir() . '/projects';
	opendir my $dir, $projects or return ();
	my @folders = grep { !/^\./ } readdir $dir;
	closedir $dir;

	my @roots = map { /^worktree (.+)/ ? $1 : () } lines(git($repo, 'worktree', 'list', '--porcelain'));
	my %files;
	for my $folder (@folders) {
		my $current = $session && "$projects/$folder/$session.jsonl";
		$files{$current} = 1 if $current && -f $current;
		my @near = grep {
			(my $slug = $_) =~ s/[^A-Za-z0-9]/-/g;
			# Very long names are cut and get a hash at the end.
			$slug = substr $slug, 0, 150;
			index(same_case($folder), same_case($slug)) == 0;
		} @roots;
		next if !@near;
		opendir my $inner, "$projects/$folder" or next;
		for my $name (grep { /\.jsonl\z/ } readdir $inner) {
			my $file = "$projects/$folder/$name";
			my $cwd = first_cwd($file);
			$files{$file} = 1 if !defined $cwd || grep { inside($cwd, $_) } @roots;
		}
		closedir $inner;
	}
	return sort keys %files;
}

sub first_cwd {
	my ($file) = @_;
	open my $in, '<:raw', $file or return undef;
	while (my $line = <$in>) {
		next if $line !~ /"cwd"\s*:\s*("(?:[^"\\]|\\.)*")/;
		my $cwd = eval { JSON::PP->new->utf8->allow_nonref->decode($1) };
		utf8::encode($cwd) if defined $cwd;
		return $cwd;
	}
	return undef;
}

sub text_of {
	my ($content) = @_;
	return $content if !ref $content;
	return '' if ref $content ne 'ARRAY';
	my @parts;
	for my $block (grep { ref eq 'HASH' } @$content) {
		my $type = $block->{type} // '';
		return '' if $type eq 'tool_result';
		push @parts, $block->{text} // '' if $type eq 'text';
		push @parts, '[image, not shown here]' if $type eq 'image';
	}
	return join "\n", @parts;
}

# What the user wrote in one record, or nothing.
sub message_of {
	my ($record) = @_;
	return if ref $record ne 'HASH';
	return if $record->{isSidechain} || $record->{isMeta} || $record->{isCompactSummary};
	my $type = $record->{type} // '';

	my ($text, $origin, $source, $kind);
	if ($type eq 'user') {
		my $message = $record->{message};
		return if ref $message ne 'HASH' || ($message->{role} // 'user') ne 'user';
		my $result = $record->{toolUseResult};
		if (ref $result eq 'HASH' && ref $result->{answers} eq 'HASH') {
			my $answers = $result->{answers};
			my @pairs = map {
				my $answer = $answers->{$_};
				$answer = join ', ', @$answer if ref $answer eq 'ARRAY';
				"Question from Claude: $_\nAnswer: " . ($answer // '');
			} sort keys %$answers;
			return @pairs ? { kind => 'answer', text => join "\n\n", @pairs } : ();
		}
		$text = text_of($message->{content});
		($origin, $source) = @$record{qw(origin promptSource)};
	}
	elsif ($type eq 'attachment') {
		# Typed while Claude was working.
		my $queued = $record->{attachment};
		return if ref $queued ne 'HASH' || ($queued->{type} // '') ne 'queued_command';
		return if $queued->{isMeta} || ($queued->{commandMode} // 'prompt') ne 'prompt';
		$text = text_of($queued->{prompt});
		($origin, $source) = @$queued{qw(origin promptSource)};
	}
	else { return }

	$text //= '';
	my $human = ref $origin eq 'HASH' ? ($origin->{kind} // '') eq 'human' : undef;
	return if defined $human && !$human;
	return if ($source // '') eq 'system';

	$text =~ s{<system-reminder>.*?</system-reminder>}{}gs;
	if ($text =~ m{^\s*<command-(?:name|message)>}) {
		my ($name) = $text =~ m{<command-name>\s*(.*?)\s*</command-name>}s;
		my ($args) = $text =~ m{<command-args>(.*?)</command-args>}s;
		return if ($args // '') !~ /\S/;
		$text = ($name // '') . " $args";
	}
	return if !$human && $text =~ $GENERATED;
	return if $text !~ /\S/;
	$text =~ s/^\s+|\s+\z//g;

	$kind = ($source // '') eq 'suggestion_accepted' ? 'suggestion' : 'message';
	return { kind => $kind, text => $text };
}

# Messages from $since (up to $until, when given), oldest first, and the last
# few written before that.
sub collect {
	my ($repo, %want) = @_;
	my %found = (messages => [], earlier => [], files => 0, notes => []);
	if (!eval { require JSON::PP; 1 }) {
		push @{ $found{notes} }, 'Perl has no JSON::PP module, so the transcripts could not be read.';
		return \%found;
	}
	my $json = JSON::PP->new->utf8;
	my (%seen, @all, $strange);
	for my $file (session_files($repo, $want{session})) {
		next if ((stat $file)[9] // 0) < $want{since};
		open my $in, '<:raw', $file or next;
		$found{files}++;
		my $known = 0;
		while (my $line = <$in>) {
			# Decoding is slow and most of a transcript is tool output.
			next if $line !~ /"type"\s*:\s*"(?:user|queued_command)"/;
			$known = 1;
			next if $line =~ /"type"\s*:\s*"tool_result"/ && $line !~ /"answers"\s*:/;
			my $record = eval { $json->decode($line) } or next;
			my $message = eval { message_of($record) } or next;
			my $time = epoch($record->{timestamp}) // next;
			next if $want{until} && $time > $want{until};
			# A forked session repeats the records of the first one.
			next if $seen{"$time $message->{text}"}++;
			if (length $message->{text} > $LONGEST) {
				my $rest = length($message->{text}) - $LONGEST;
				$message->{text} = substr($message->{text}, 0, $LONGEST) . "\n[cut here: $rest more characters]";
			}
			push @all, { %$message, time => $time };
		}
		$strange++ if !$known && -s $file;
	}
	@all = sort { $a->{time} <=> $b->{time} } @all;
	$found{messages} = [grep { $_->{time} >= $want{since} } @all];
	my @earlier = grep { $_->{time} < $want{since} } @all;
	splice @earlier, 0, @earlier - 5 if @earlier > 5;
	$found{earlier} = \@earlier;
	push @{ $found{notes} }, "$strange transcript(s) hold no record of a known kind: the format may have changed."
		if $strange;
	return \%found;
}

1;
