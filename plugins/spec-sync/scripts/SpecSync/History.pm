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

# Letters of one message, of a pasted block in it, and of a plan that the user
# approved.
my ($LONGEST, $PASTED, $PLAN) = (40_000, 10_000, 30_000);
# Of Claude's words before a short message, before a long one, in turns before
# the last two, and of the items that an answer names.
my ($QUOTE, $QUESTION, $EARLIER, $ITEMS) = (4_000, 600, 300, 8_000);
# Turns of Claude before the last one that are shown.
my $TURNS = 4;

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

# What the user said with one record: { kind, text, quote, queued, via, cuts },
# or nothing. A quote given here is what the user answered or approved. $tools
# tells the name of the tool that a result belongs to.
sub message_of {
	my ($record, $tools) = @_;
	return if $record->{isMeta} || $record->{isCompactSummary};
	my $note = $record->{attachment};
	return if $note && (ref $note ne 'HASH' || ($note->{type} // '') ne 'queued_command'
		|| $note->{isMeta} || ($note->{commandMode} // 'prompt') ne 'prompt');
	return if !$note && (($record->{type} // '') ne 'user' || ref $record->{message} ne 'HASH' || ($record->{message}{role} // 'user') ne 'user');
	my $from = $note // $record;
	my $content = $note ? $note->{prompt} : $record->{message}{content};
	my ($result) = grep { ($_->{type} // '') eq 'tool_result' } blocks($content);
	return through_tool($tools->{ $result->{tool_use_id} // '' }, $result, $record->{toolUseResult}) if $result;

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
# approving a plan, or saying why a call was refused. A file or a command can
# print the same words, so the tool and the form of the record decide, not the
# text. Returns { lost => 1 } for a result that looks like words of the user
# but whose tool is not in the history.
sub through_tool {
	my ($tool, $block, $result) = @_;
	my $text = text_of($block->{content});
	my $refused = $block->{is_error} && $text =~ /^The user doesn't want to /;
	if (!defined $tool) {
		return if !$refused && $text !~ /^User has (?:approved your plan|answered your questions)/;
		return { lost => 1 };
	}
	if ($refused) {
		# The error of an MCP server is its own text with "Error: " before it.
		return if ref $result || ($result // '') !~ ($tool =~ /^mcp__/ ? qr/^User rejected/ : qr/^(?:User rejected|Error: The user doesn't want to )/);
		return $text =~ /the user said:\s*(.*?)\s*(?:\n\nNote: .*)?\z/s && length $1 ? { kind => 'refusal', text => $1 } : ();
	}
	return if $block->{is_error};
	return answered($result) if $tool eq 'AskUserQuestion';
	return if $tool ne 'ExitPlanMode' || $text !~ /^User has approved/;
	my $plan = ref $result eq 'HASH' && $result->{plan} || ($text =~ /## Approved Plan.*?\n(.*)/s)[0] || '[the plan is not in the history]';
	my @cuts;
	return { kind => 'plan', text => 'Approved.', quote => shown(mask($plan), $PLAN, 'the plan', \@cuts), cuts => \@cuts };
}

sub answered {
	my ($result) = @_;
	return { lost => 1 } if ref $result ne 'HASH' || ref $result->{answers} ne 'HASH' || !%{ $result->{answers} };
	my (@asked, @answers, @cuts);
	my $answers = $result->{answers};
	my $added = ref $result->{annotations} eq 'HASH' ? $result->{annotations} : {};
	my %options = map { $_->{question} // '' => [blocks($_->{options})] } blocks($result->{questions});
	for my $question (sort keys %$answers) {
		my $answer = $answers->{$question};
		my %is = map { $_ => 1 } ref $answer eq 'ARRAY' ? @$answer : ($answer // '', split /,\s*/, $answer // '');
		my $number = keys %$answers > 1 ? @answers + 1 . '. ' : '';
		push @asked, "$number$question", map { "$_->{label}: $_->{description}" }
			grep { $is{ $_->{label} // '' } && $_->{description} } @{ $options{$question} || [] };
		# What the user typed beside the option that they chose.
		my $notes = ref $added->{$question} eq 'HASH' ? $added->{$question}{notes} // '' : '';
		push @answers, $number . (ref $answer eq 'ARRAY' ? join ', ', @$answer : $answer // '') . ($notes =~ /\S/ ? "\n$notes" : '');
	}
	return { kind => 'answer', text => join("\n", @answers), quote => shown(mask(join "\n", @asked), $ITEMS, 'the question', \@cuts), cuts => \@cuts };
}

# A text, cut with a mark if it is too long. What was cut is added to a list, so
# that the user can be told. Mask it before: half a key does not look like one.
sub shown {
	my ($text, $longest, $what, $cuts) = @_;
	my ($kept, $over) = cut($text, $longest);
	return $kept if !$over;
	push @$cuts, "$what, $over characters";
	return "$kept\n[cut here: $over more characters]";
}

# The text of an assistant's record, and whether it ended the turn.
sub spoken {
	my ($record) = @_;
	return if ($record->{type} // '') ne 'assistant';
	my $message = $record->{message};
	return if ref $message ne 'HASH' || ($message->{model} // '') eq '<synthetic>';
	my $text = text_of($message->{content});
	return if $text !~ /\S/;
	return { text => $text, ended => ($message->{stop_reason} // '') eq 'end_turn', time => epoch($record->{timestamp}), id => $message->{id} // '' };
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

# The items of a list in Claude's words that have one of the wanted names, with
# their details.
sub items_of {
	my ($text, $wanted) = @_;
	my ($items, $on, $depth) = ('', 0, 0);
	for my $line (split /\n/, $text) {
		my ($indent, $name) = $line =~ /^(\s*)[|*#(\-\s]*(?:\p{L}{3,}\s+)?(\d{1,2}|\p{Lu})(?=\*{0,2}(?:[.):|]|\s+[-\x{2013}\x{2014}]))/;
		if (defined $name && (!$on || length $indent <= $depth)) { ($on, $depth) = ($wanted->{$name}, length $indent) }
		elsif ($line =~ /^#/) { $on = 0 }
		$items .= "$line\n" if $on;
	}
	return $items;
}

# The part of Claude's words that a message needs: all of them when they are
# short, otherwise the items that the message names, and the end, where the
# question usually is. The rules look at no words, so they hold in every
# language. Gives the same of the turn before the last, as a user can answer
# that one when the last asks nothing or has a list of its own. Of still older
# turns only the items and a short end.
sub quotes_for {
	my ($message, @turns) = @_;
	utf8::decode(my $answer = $message->{text});
	my $words = () = $answer =~ /\S+/g;
	my %wanted = names_in($answer);
	my $longest = $words <= 60 && length $answer <= 500 ? $QUOTE : $QUESTION;
	my @quotes;
	for my $turn (reverse @turns) {
		utf8::decode(my $text = mask($turn->{text}));
		my $result;
		if (length $text > $longest) {
			my $items = items_of($text, \%wanted);
			my $over = length($items) - $ITEMS;
			if ($over > 0) {
				$items = substr($items, 0, $ITEMS) . "\n[cut here: $over more characters]\n";
				push @{ $message->{cuts} }, "the items that it names, $over characters";
			}
			$result = "[only the items with a number or letter that stands in the answer]\n$items\n" if $items ne '';
			$text = "[only the end]\n" . substr $text, -($items ne '' && $longest > 1000 ? 1000 : $longest);
		}
		utf8::encode($text = ($result // '') . $text);
		push @quotes, { time => $turn->{time}, text => $text };
		$longest = @quotes == 1 ? $QUOTE : $EARLIER;
	}
	return @quotes;
}

# One session: its messages, and whether it holds any record of a user.
#
# A user can go back to an earlier point and write something else there. The
# file keeps both ways, and only "parentUuid" tells where each record belongs.
sub read_session {
	my ($in, $tools, $lost) = @_;
	my ($known, @messages);
	# The records that have an id: { up, words, message, before }. "up" is the
	# place of the record before, -1 for the first of a conversation.
	my (@tree, %place);
	my ($prompt, $marked);
	# Claude's texts since the last message of the user, and the turns that
	# this message could see.
	my (@said, @before);
	while (my $line = <$in>) {
		my $record = eval { decode($line) };
		next if ref $record ne 'HASH' || $record->{isSidechain};
		my $type = $record->{type} // '';
		$known = 1 if $type eq 'user' || ref $record->{attachment} eq 'HASH' && ($record->{attachment}{type} // '') eq 'queued_command';
		if ($type eq 'assistant' && ref $record->{message} eq 'HASH') {
			$tools->{ $_->{id} // '' } = $_->{name} for grep { ($_->{type} // '') eq 'tool_use' } blocks($record->{message}{content});
		}
		my $here;
		if (defined $record->{uuid}) {
			# A summary of a long session begins anew; what is before it still counts.
			my $up = $record->{parentUuid} // $record->{logicalParentUuid};
			my $follows = defined $up || ($record->{subtype} // '') eq 'compact_boundary';
			$here = { up => defined $up && exists $place{$up} ? $place{$up} : $follows ? $#tree : -1 };
			$place{ $record->{uuid} } = @tree;
			push @tree, $here;
		}
		# Claude goes on there, so it was not left: a second window had
		# written into the same session.
		not_left(\@tree, $here->{up}) if $marked && $here && $type eq 'assistant';
		if (my $words = eval { spoken($record) }) {
			push @said, $words;
			$here->{words} = $words if $here;
			next;
		}
		my $message = eval { message_of($record, $tools) } or next;
		if ($message->{lost}) { $$lost++; next }
		$message->{time} = epoch($record->{timestamp}) // next;
		if ($here) {
			my $typed = !$message->{queued} && $message->{kind} =~ /^(?:message|suggestion|program)\z/;
			if ($typed && defined $prompt && $here->{up} < $prompt) {
				# Without a record before it a message begins a new conversation.
				if ($here->{up} >= 0 && is_above(\@tree, $here->{up}, $prompt)) {
					my $branch = $prompt;
					$branch = $tree[$branch]{up} while $tree[$branch]{up} != $here->{up};
					$tree[$_]{message}{left} = $marked = 1 for grep { $tree[$_]{message} && is_above(\@tree, $branch, $_) } $branch .. $#tree - 1;
				}
				else { not_left(\@tree, $here->{up}) }
				(my $said, @before) = heard(\@tree, $here->{up});
				@said = @$said;
			}
			$prompt = $#tree if $typed;
			$here->{message} = $message;
		}
		# What ended a turn waits for an answer. A message typed in the
		# middle of the work answers what came before that work.
		my @ended;
		for (grep { $_->{ended} } @said) {
			# One answer can be written as several records.
			if (@ended && $_->{id} ne '' && $_->{id} eq $ended[-1]{id}) { $ended[-1] = { %$_, text => "$ended[-1]{text}\n\n$_->{text}" } }
			else { push @ended, $_ }
		}
		@ended = $said[-1] if !@ended && @said && !$message->{queued};
		@before = @ended if @ended;
		@said = ();
		$here->{before} = [@before] if $here;
		$message->{text} = mask($message->{text});
		$message->{copied} = $record->{forkedFrom} ? 1 : 0;
		$message->{stamp} = $record->{timestamp};
		if (!defined $message->{quote} && @before) {
			my @turns = @before > $TURNS + 1 ? @before[-$TURNS - 1 .. -1] : @before;
			my ($last, @earlier) = quotes_for($message, @turns);
			$message->{quote} = $last->{text};
			$message->{earlier} = [reverse @earlier] if @earlier;
		}
		push @messages, $message;
	}
	return ($known, @messages);
}

# Whether a record stands on the way from another one to the beginning.
sub is_above {
	my ($tree, $high, $low) = @_;
	$low = $tree->[$low]{up} while $low > $high;
	return $low == $high;
}

# Takes the mark from the branch that goes on after a place.
sub not_left {
	my ($tree, $at) = @_;
	for (; $at >= 0; $at = $tree->[$at]{up}) {
		my $message = $tree->[$at]{message} or next;
		last if !delete $message->{left};
	}
}

# Claude's words from a place back to the last message of the user, and the
# turns that this message saw.
sub heard {
	my ($tree, $at) = @_;
	my @said;
	for (; $at >= 0; $at = $tree->[$at]{up}) {
		my $record = $tree->[$at];
		return (\@said, @{ $record->{before} || [] }) if $record->{message};
		unshift @said, $record->{words} if $record->{words};
	}
	return \@said;
}

# Returns { messages => [...], files, strange, lost }. A message is
# { time, kind, text, parts, quote, earlier, via, session, left, cuts }.
sub messages {
	my ($since, @files) = @_;
	my (%all, @order, %tools);
	my ($strange, $lost) = (0, 0);
	for my $file (@files) {
		open my $in, '<:raw', $file or next;
		my ($session) = $file =~ m{([^/]+)\.jsonl\z};
		my ($known, @messages) = read_session($in, \%tools, \$lost);
		$strange++ if !$known && -s $file;
		for my $message (grep { $_->{time} >= $since } @messages) {
			$message->{session} = $session;
			# A resumed, forked or copied session repeats the records of the
			# first one. The original stays, with the quote of a copy if it
			# has none of its own. It is left only if it is so in every copy.
			my $key = "$message->{stamp} $message->{text}";
			my $old = $all{$key};
			push @order, $key if !$old;
			my ($stays, $other) = !$old || $old->{copied} && !$message->{copied} ? ($message, $old) : ($old, $message);
			if ($other) {
				@$stays{qw(quote earlier)} = @$other{qw(quote earlier)} if !defined $stays->{quote};
				delete $stays->{left} if !$other->{left};
			}
			$all{$key} = $stays;
		}
	}
	my %place = map { $order[$_] => $_ } 0 .. $#order;
	my @messages = map { $all{$_} } sort { $all{$a}{time} <=> $all{$b}{time} || $a cmp $b || $place{$a} <=> $place{$b} } @order;
	for my $message (@messages) {
		$message->{parts} = [map {
			my ($who, $text) = @$_;
			[$who, shown($text, $who eq 'user' ? ($LONGEST, 'the message') : ($PASTED, 'the pasted text'), $message->{cuts} ||= [])];
		} parts($message->{text})];
	}
	return { messages => \@messages, files => scalar @files, strange => $strange, lost => $lost };
}

1;
