package SpecSync::History;

# What the user wrote in the session transcripts, oldest first, each with the
# words of Claude it answers. The rules of who said what come from
# change-review (Transcripts.pm) and agent-retro (History.pm).
#
# The format is not documented and changes between versions, so nothing here
# may die: what is not understood is skipped, and the caller is told when a
# file holds no record of the expected kind.

use strict;
use warnings;
use Exporter 'import';
use SpecSync::Json qw(decode);
use SpecSync::Text qw(epoch mask cut);

our @EXPORT_OK = qw(messages parts);

# Letters of one message, of a pasted block in it, of a plan that the user
# approved, of Claude's words before a short message and before a long one.
my ($LONGEST, $PASTED, $PLAN, $QUOTE, $QUESTION) = (20_000, 3_000, 12_000, 4_000, 600);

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

sub blocks { return ref $_[0] eq 'ARRAY' ? grep { ref eq 'HASH' } @{ $_[0] } : () }

sub text_of {
	my ($content) = @_;
	return $content // '' if !ref $content;
	return join "\n", map { ($_->{type} // '') eq 'image' ? '[image, not shown here]' : $_->{text} // '' }
		grep { ($_->{type} // '') =~ /^(?:text|image)\z/ } blocks($content);
}

# Splits a message into what the user typed and what was pasted into it, which
# somebody or something else may have written. A block that ends with its own
# number cannot be ended by a mark inside the pasted text.
sub parts {
	my ($text) = @_;
	my @parts;
	while ($text =~ /\G(.*?)<pasted_content(?:\s+id="(\w+)")?\s*>/gcs) {
		my ($typed, $id) = ($1, $2);
		push @parts, [user => $typed] if $typed =~ /\S/;
		my $end = defined $id ? qr{</pasted_content\s+id="$id"\s*>} : qr{</pasted_content\s*>};
		my $pasted = $text =~ /\G(.*?)$end/gcs ? $1 : $text =~ /\G(.*)\z/gcs ? $1 : '';
		push @parts, [other => $pasted];
	}
	my $rest = substr $text, pos($text) // 0;
	push @parts, [user => $rest] if $rest =~ /\S/;
	return @parts;
}

# What the user said with one record: { kind, text, quote, queued, via }, or
# nothing. A quote given here is what the user answered or approved.
sub message_of {
	my ($record) = @_;
	return if ref $record ne 'HASH' || $record->{isSidechain} || $record->{isMeta} || $record->{isCompactSummary};
	my $note = $record->{attachment};
	return if $note && (ref $note ne 'HASH' || ($note->{type} // '') ne 'queued_command'
		|| $note->{isMeta} || ($note->{commandMode} // 'prompt') ne 'prompt');
	return if !$note && (($record->{type} // '') ne 'user' || ref $record->{message} ne 'HASH' || ($record->{message}{role} // 'user') ne 'user');
	my $from = $note // $record;
	my $content = $note ? $note->{prompt} : $record->{message}{content};
	my ($result) = grep { ($_->{type} // '') eq 'tool_result' } blocks($content);
	return through_tool($record->{toolUseResult}, text_of($result->{content})) if $result;

	my $origin = ref $from->{origin} eq 'HASH' ? $from->{origin}{kind} // '' : undef;
	my $source = $from->{promptSource} // '';
	return if defined $origin && $origin ne 'human' || $source eq 'system';
	my $text = text_of($content);
	$text =~ s{<system-reminder>.*?</system-reminder>}{}gs;
	if ($text =~ m{^\s*<command-(?:name|message)>}) {
		my ($name) = $text =~ m{<command-name>\s*(.*?)\s*</command-name>}s;
		my ($rest) = $text =~ m{<command-args>\s*(.*?)\s*</command-args>}s;
		return if !length($rest // '');
		$text = ($name // '') . " $rest";
	}
	return if !defined $origin && $text =~ $GENERATED || $text !~ /\S/;
	my %said = (kind => 'message', text => $text, queued => $note ? 1 : 0);
	$said{kind} = 'suggestion' if $source eq 'suggestion_accepted';
	# An application of the user or a script: the record does not tell.
	@said{qw(kind via)} = ('program', $record->{entrypoint} // 'not named') if $source eq 'sdk';
	return \%said;
}

# The user also speaks through the results of tools: by answering a question,
# approving a plan, or saying why a call was refused.
sub through_tool {
	my ($result, $text) = @_;
	if (ref $result eq 'HASH' && ref $result->{answers} eq 'HASH' && %{ $result->{answers} }) {
		my (@asked, @answers);
		my $answers = $result->{answers};
		my %options = map { $_->{question} // '' => [blocks($_->{options})] } blocks($result->{questions});
		for my $question (sort keys %$answers) {
			my $answer = $answers->{$question};
			my %is = map { $_ => 1 } ref $answer eq 'ARRAY' ? @$answer : ($answer // '', split /,\s*/, $answer // '');
			my $number = keys %$answers > 1 ? @answers + 1 . '. ' : '';
			push @asked, "$number$question", map { "$_->{label}: $_->{description}" }
				grep { $is{ $_->{label} // '' } && $_->{description} } @{ $options{$question} || [] };
			push @answers, $number . (ref $answer eq 'ARRAY' ? join ', ', @$answer : $answer // '');
		}
		return { kind => 'answer', text => join("\n", @answers), quote => (cut(mask(join "\n", @asked), $QUOTE))[0] };
	}
	if ($text =~ /^User has approved your plan/) {
		my $plan = ref $result eq 'HASH' && $result->{plan} || ($text =~ /## Approved Plan.*?\n(.*)/s)[0] || '[the plan is not in the history]';
		return { kind => 'plan', text => 'Approved.', quote => (cut(mask($plan), $PLAN))[0] };
	}
	return { kind => 'refusal', text => $1 } if $text =~ /^The user doesn't want to .*?the user said:\s*(.*?)\s*(?:\n\nNote: .*)?\z/s && length $1;
	return;
}

# The text of an assistant's record, and whether it ended the turn.
sub spoken {
	my ($record) = @_;
	return if ref $record ne 'HASH' || ($record->{type} // '') ne 'assistant' || $record->{isSidechain};
	my $message = $record->{message};
	return if ref $message ne 'HASH' || ($message->{model} // '') eq '<synthetic>';
	my $text = text_of($message->{content});
	return $text =~ /\S/ ? { text => $text, ended => ($message->{stop_reason} // '') eq 'end_turn' } : ();
}

# Numbers and capital letters by which an answer can name what it accepts:
# "2 - fix it", "yes, 2", "1, 3: yes", "4-6 no", "option B".
sub names_in {
	my ($answer) = @_;
	my %names = map { $_ => 1 } $answer =~ /(?<![\w.,:\/-])(\d{1,2}|\p{Lu})(?![\w\/]|[.,:]\d)/g;
	while ($answer =~ /(?<![\w.,:\/-])(\d{1,2})\s?[-\x{2013}]\s?(\d{1,2})(?![\w\/-]|[.,:]\d)/g) {
		@names{$1 .. $2} = (1) x ($2 - $1 + 1) if $1 < $2;
	}
	return %names;
}

# The part of Claude's words that a message needs: all of them when they are
# short, otherwise the items that a short message names, and the end, where the
# question usually is. The rules look at no words, so they hold in every
# language.
sub quote_for {
	my ($message, @said) = @_;
	my $text = join "\n\n", @said;
	utf8::decode($text);
	utf8::decode(my $answer = $message);
	my $words = () = $answer =~ /\S+/g;
	my ($result, $longest) = ('', $words <= 60 && length $answer <= 500 ? $QUOTE : $QUESTION);
	if (length $text > $longest) {
		my %wanted = $longest == $QUOTE ? names_in($answer) : ();
		my ($items, $on, $depth) = ('', 0, 0);
		for my $line (%wanted ? split /\n/, $text : ()) {
			my ($indent, $name) = $line =~ /^(\s*)[|*#(\-\s]*(?:\p{L}{3,}\s+)?(\d{1,2}|\p{Lu})(?=\*{0,2}(?:[.):|]|\s+[-\x{2013}\x{2014}]))/;
			if (defined $name && (!$on || length $indent <= $depth)) { ($on, $depth) = ($wanted{$name}, length $indent) }
			elsif ($line =~ /^#/) { $on = 0 }
			$items .= "$line\n" if $on;
		}
		$items = substr $items, 0, $longest - 1000 if length $items > $longest - 1000;
		$result = "[only the items that the answer names]\n$items\n" if $items ne '';
		$text = "[only the end]\n" . substr $text, $items ne "" ? -1000 : -$longest;
	}
	$result .= $text;
	utf8::encode($result);
	return $result;
}

# Returns { messages => [...], files, strange }. A message is
# { time, kind, text, quote, via, session }.
sub messages {
	my ($since, @files) = @_;
	my (%all, @order, $strange);
	for my $file (@files) {
		open my $in, '<:raw', $file or next;
		my ($session) = $file =~ m{([^/]+)\.jsonl\z};
		my $known = 0;
		# Claude's texts since the last message of the user, and the texts
		# that message could see.
		my (@said, @before);
		while (my $line = <$in>) {
			# Most of a transcript is the output of tools.
			if ($line =~ /"type"\s*:\s*"assistant"/ && $line =~ /"type"\s*:\s*"text"/) {
				my $words = eval { spoken(decode($line)) };
				push @said, $words if $words;
			}
			next if $line !~ /"type"\s*:\s*"(?:user|queued_command)"/;
			$known = 1;
			next if $line =~ /"type"\s*:\s*"tool_result"/ && $line !~ /"answers"\s*:|User has approved your plan|the user said:/;
			my $record = eval { decode($line) } or next;
			my $message = eval { message_of($record) } or next;
			# What ended a turn waits for an answer. A message typed in the
			# middle of the work answers what came before that work.
			my @ended = map { $_->{text} } grep { $_->{ended} } @said;
			@ended = $said[-1]{text} if !@ended && @said && !$message->{queued};
			@before = @ended if @ended;
			@said = ();
			my $time = epoch($record->{timestamp}) // next;
			next if $time < $since;
			# Masked before anything is cut, as half a key does not look like one.
			$message->{text} = mask($message->{text});
			$message->{quote} //= quote_for($message->{text}, map { mask($_) } @before) if @before;
			@$message{qw(time session copied)} = ($time, $session, $record->{forkedFrom} ? 1 : 0);
			# A resumed, forked or copied session repeats the records of the
			# first one. The original stays, with the quote of a copy if it
			# has none of its own.
			my $key = "$record->{timestamp} $message->{text}";
			my $old = $all{$key};
			push @order, $key if !$old;
			if (!$old || $old->{copied} && !$message->{copied}) {
				$message->{quote} //= $old->{quote} if $old;
				$all{$key} = $message;
			}
			else { $old->{quote} //= $message->{quote} }
		}
		$strange++ if !$known && -s $file;
	}
	my %place = map { $order[$_] => $_ } 0 .. $#order;
	my @messages = map { $all{$_} } sort { $all{$a}{time} <=> $all{$b}{time} || $a cmp $b || $place{$a} <=> $place{$b} } @order;
	for my $message (@messages) {
		$message->{parts} = [map {
			my ($who, $text) = @$_;
			my ($kept, $over) = cut($text, $who eq 'user' ? $LONGEST : $PASTED);
			[$who, $kept . ($over ? "\n[cut here: $over more characters]" : '')];
		} parts($message->{text})];
	}
	return { messages => \@messages, files => scalar @files, strange => $strange // 0 };
}

1;
