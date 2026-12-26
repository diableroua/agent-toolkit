package AgentRetro::History;

# Reads session transcripts into countable things.
#
# One reply of the model is written as several lines that repeat its usage, and
# a continued, forked or copied session repeats whole lines. So everything is
# kept under a key of its own and counted once. A copy marked as such gives way
# to the original; otherwise the file that is read first keeps it.
#
# The format is not documented and changes between versions, so nothing here
# may die: what is not understood is skipped and counted.

use strict;
use warnings;
use Exporter 'import';
use AgentRetro::Json qw(decode);
use AgentRetro::Project qw(load);
use AgentRetro::Text qw(epoch);

our @EXPORT_OK = qw(read_history short_name text_of prompt_of);

# Bytes of a tool's output from which it is worth a look, about 5,000 tokens.
our $LARGE = 20_000;

# Tokens of a context whose loss from the cache is not worth a word.
my $SMALL = 20_000;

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

# How a file is called in a report: 1a2b3c4d or 1a2b3c4d/agent-5e6f7a8b.
sub short_name {
	my ($file) = @_;
	my ($session, $agent) = $file =~ m{([^/]+)/subagents/(?:.*/)?([^/]+)\.jsonl\z};
	($session) = $file =~ m{([^/]+)\.jsonl\z} if !defined $session;
	tr/A-Za-z0-9_-//cd for grep { defined } $session, $agent;
	return substr($session, 0, 8) . (defined $agent ? '/' . substr $agent, 0, 14 : '');
}

sub read_history {
	my ($until, @files) = @_;
	my %history = (
		map({ $_ => {} } qw(replies prompts calls results interruptions compactions messages agents skills types)),
		files => scalar @files, broken => 0, strange => 0, listing => 0,
	);
	read_file(\%history, $_, $until) for @files;
	return \%history;
}

sub read_file {
	my ($history, $file, $until) = @_;
	open my $in, '<:raw', $file or return $history->{strange}++;
	my $name = short_name($file);
	my %at = (history => $history, name => $name, session => $name, open => [], asked => 0);
	if ($name =~ m{^(.*?)/}) {
		$at{session} = $1;
		(my $about = $file) =~ s/\.jsonl\z/.meta.json/;
		my $meta = load($about);
		$at{agent} = $history->{agents}{$name} =
			{ name => $name, type => $meta->{agentType}, about => $meta->{description}, call => $meta->{toolUseId} };
	}
	my $known = 0;
	while (my $line = <$in>) {
		# Most other lines are the program's own notes.
		next if $line !~ /"type"\s*:\s*"(?:user|assistant|queued_command|skill_listing|agent_listing_delta)"|"compact_boundary"/;
		my $record = eval { decode($line) };
		if (ref $record ne 'HASH') {
			$history->{broken}++;
			next;
		}
		my $type = $record->{type} // '';
		my $read = { user => \&user, assistant => \&assistant, attachment => \&attachment, system => \&system_note }->{$type} or next;
		my $time = epoch($record->{timestamp}) // next;
		$known = 1;
		next if $time >= $until;
		@at{qw(place copied time)} = ("$name:$.", $record->{forkedFrom} ? 1 : 0, $time);
		$read->(\%at, $record);
	}
	leave_context(\%at);
	$history->{strange}++ if !$known && -s $file;
}

# Keeps a thing under its key. Returns it, and whether it was new.
sub once {
	my ($at, $kind, $key, %thing) = @_;
	my $all = $at->{history}{$kind};
	my $old = $all->{$key};
	return ($old, 0) if $old && !($old->{copied} && !$at->{copied});
	my %place = (time => $at->{time}, copied => $at->{copied}, place => $at->{place},
		session => $at->{session}, agent => $at->{agent}, prompt => $at->{prompt});
	# What was already noted about a copy stays, only its place is corrected.
	$all->{$key} = $old ? $old : \%thing;
	@{ $all->{$key} }{ keys %place } = values %place;
	return ($all->{$key}, !$old);
}

sub assistant {
	my ($at, $record) = @_;
	my $message = $record->{message};
	return if ref $message ne 'HASH';
	$at->{failed} = $record->{isApiErrorMessage} ? 1 : 0;
	return if ($message->{model} // '') eq '<synthetic>';
	my $usage = $message->{usage};
	my $id = $message->{id} // $record->{requestId} // $record->{uuid};
	return if ref $usage ne 'HASH' || !defined $id;
	$at->{agent}{type} //= $record->{attributionAgent} if $at->{agent};

	my $written = $usage->{cache_creation_input_tokens} // 0;
	my $hour = ref $usage->{cache_creation} eq 'HASH' ? $usage->{cache_creation}{ephemeral_1h_input_tokens} // 0 : 0;
	my %tokens = (input => $usage->{input_tokens} // 0, output => $usage->{output_tokens} // 0,
		read => $usage->{cache_read_input_tokens} // 0, write_5m => $written - $hour, write_1h => $hour);
	# The provider keeps a prompt for minutes from the request that used it last.
	# A request is as old as the last thing it brought: a message or a result.
	if ($id ne ($at->{id} // '')) {
		@$at{qw(id requested_before requested)} = ($id, $at->{requested}, delete $at->{brought} // $at->{time});
	}
	my ($reply, $new) = once($at, 'replies', $id, model => $message->{model} // 'not named', tokens => \%tokens,
		fast => ($usage->{speed} // '') eq 'fast', us => ($usage->{inference_geo} // '') eq 'us',
		skill => $record->{attributionSkill}, version => $record->{version} // '?', effort => $record->{effort} // '?');
	if ($new) {
		$at->{asked}++;
		my $before = $at->{context} // 0;
		if ($before >= $SMALL && $tokens{read} < $before / 2) {
			$reply->{lost} = $written < $before - $tokens{read} ? $written : $before - $tokens{read};
			$reply->{pause} = $at->{requested} - $at->{requested_before};
			$reply->{waited} = $at->{waited};
			$reply->{switched} = $at->{model} ne $reply->{model};
		}
	}
	@$at{qw(context model)} = ($tokens{input} + $tokens{read} + $written, $reply->{model});
	# The first lines of a reply can be written before it is complete.
	$reply->{tokens} = \%tokens if $tokens{output} > $reply->{tokens}{output};
	$at->{reply} = $reply;

	$at->{ended} = ($message->{stop_reason} // '') ne 'tool_use';
	for my $block (grep { ref eq 'HASH' && ($_->{type} // '') eq 'tool_use' && defined $_->{id} } blocks($message->{content})) {
		my $input = ref $block->{input} eq 'HASH' ? $block->{input} : {};
		$at->{ended} = 1 if ($block->{name} // '') eq 'SubagentHandback';
		once($at, 'calls', $block->{id}, tool => $block->{name} // '?', input => $input, skill => $record->{attributionSkill});
	}
}

# The latest counts: a message typed during the work is written after the result
# it waited for, with the time when it was typed.
sub brought {
	my ($at) = @_;
	$at->{brought} = $at->{time} if $at->{time} > ($at->{brought} // 0);
}

sub user {
	my ($at, $record) = @_;
	my $message = $record->{message};
	return if ref $message ne 'HASH';
	my @results = grep { ref eq 'HASH' && ($_->{type} // '') eq 'tool_result' } blocks($message->{content});
	# Whether the next reply comes after a tool or after a message.
	$at->{waited} = @results ? 1 : 0;
	brought($at);
	for my $block (@results) {
		my $text = text_of($block->{content});
		my $refused = $block->{is_error} && ($text =~ /^The user doesn't want to /
			|| !ref $record->{toolUseResult} && ($record->{toolUseResult} // '') =~ /^User rejected/);
		my ($result) = once($at, 'results', $block->{tool_use_id} // $at->{place}, size => length $text,
			refused => $refused ? 1 : 0, error => $block->{is_error} && !$refused ? substr($text, 0, 4000) : undef, again => 0);
		push @{ $at->{open} }, [$result, $at->{asked}, $at->{reply}] if length $text >= $LARGE;
	}
	if ($record->{isCompactSummary}) { return leave_context($at) }

	my $text = text_of($message->{content});
	if ($text =~ /^\[Request interrupted by user/) {
		once($at, 'interruptions', $at->{time});
		$at->{interrupted} = 1;
		return;
	}
	return from_lead($at, $record->{origin}) if $at->{agent};
	if ($text =~ m{<command-name>\s*/?([^<\s]+)}) {
		once($at, 'skills', "$at->{time} $1", name => $1);
	}
	prompt($at, prompt_of($record));
}

sub attachment {
	my ($at, $record) = @_;
	my $note = $record->{attachment};
	return if ref $note ne 'HASH';
	my $type = $note->{type} // '';
	my $history = $at->{history};
	if ($type eq 'queued_command') {
		brought($at);
		return from_lead($at, $note->{origin}, 1) if $at->{agent};
		prompt($at, prompt_of($record), 'typed during the work');
	}
	elsif ($type eq 'skill_listing' && ref $note->{names} eq 'ARRAY') {
		my $size = length text_of($note->{content});
		$history->{listing} = $size if $size > $history->{listing};
		push @{ $history->{listed}{skill}{$_} }, $at->{time} for @{ $note->{names} };
	}
	elsif ($type eq 'agent_listing_delta' && ref $note->{addedTypes} eq 'ARRAY') {
		my %own = map { $_ => 1 } ref $note->{builtInTypes} eq 'ARRAY' ? @{ $note->{builtInTypes} } : ();
		push @{ $history->{listed}{agent}{$_} }, $at->{time} for grep { !$own{$_} } @{ $note->{addedTypes} };
	}
}

sub system_note {
	my ($at, $record) = @_;
	return if ($record->{subtype} // '') ne 'compact_boundary';
	my $about = ref $record->{compactMetadata} eq 'HASH' ? $record->{compactMetadata} : {};
	once($at, 'compactions', "$at->{time} " . ($about->{preTokens} // ''),
		by => $about->{trigger} // '?', tokens => $about->{preTokens} // 0);
	leave_context($at);
}

# A message of the main session to its agent: sent back when the agent had
# finished, resumed when it had been cut off, else said during its work.
sub from_lead {
	my ($at, $origin, $queued) = @_;
	return if ref $origin ne 'HASH' || ($origin->{kind} // '') ne 'coordinator';
	my $kind = $queued ? 'meanwhile' : $at->{failed} || !$at->{ended} ? 'resumed' : 'sent back';
	once($at, 'messages', "$at->{time} " . (split m{/}, $at->{name})[1], kind => $kind);
}

sub prompt {
	my ($at, $text, $mark) = @_;
	return if !defined $text;
	my ($prompt) = once($at, 'prompts', "$at->{time} $text", text => $text);
	$prompt->{marks}{$mark} = 1 if $mark;
	$prompt->{marks}{'after an interruption'} = 1 if delete $at->{interrupted};
	$at->{prompt} = $prompt;
}

# What the user wrote in one record, or undef.
sub prompt_of {
	my ($record) = @_;
	return undef if $record->{isSidechain} || $record->{isMeta} || $record->{isCompactSummary};
	my $note = $record->{attachment};
	return undef if $note && ($note->{isMeta} || ($note->{commandMode} // 'prompt') ne 'prompt');
	my $from = $note // $record;
	my $origin = ref $from->{origin} eq 'HASH' ? $from->{origin}{kind} // '' : undef;
	return undef if defined $origin && $origin ne 'human' || ($from->{promptSource} // '') eq 'system';
	my $content = $note ? $note->{prompt} : $record->{message}{content};
	return undef if grep { ref eq 'HASH' && ($_->{type} // '') eq 'tool_result' } blocks($content);
	my $text = text_of($content);
	$text =~ s{<system-reminder>.*?</system-reminder>}{}gs;
	if ($text =~ m{^\s*<command-(?:name|message)>}) {
		my ($name) = $text =~ m{<command-name>\s*(.*?)\s*</command-name>}s;
		my ($rest) = $text =~ m{<command-args>\s*(.*?)\s*</command-args>}s;
		return undef if !length($rest // '');
		$text = ($name // '') . " $rest";
	}
	return undef if !defined $origin && $text =~ $GENERATED || $text !~ /\S/;
	return $text;
}

# A compaction, or the end of the file, takes the large outputs out of the
# context. Until then every reply read them again.
sub leave_context {
	my ($at) = @_;
	for (@{ $at->{open} }) {
		my ($result, $since, $reply) = @$_;
		$result->{again} += $at->{asked} - $since;
		$result->{reply} //= $reply;
	}
	$at->{open} = [];
	$at->{context} = 0;
}

sub blocks { return ref $_[0] eq 'ARRAY' ? @{ $_[0] } : () }

sub text_of {
	my ($content) = @_;
	return $content // '' if !ref $content;
	return join "\n", map { $_->{text} // '' } grep { ref eq 'HASH' && ($_->{type} // '') eq 'text' } blocks($content);
}

1;
