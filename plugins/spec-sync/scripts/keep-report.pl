#!/usr/bin/env perl

# SubagentStop hook for the agents of this plugin. Keeps every report word for
# word, before the main session can shorten or soften it, and decides from the
# agent's own transcript whether the report counts:
#
# - nobody wrote to the agent after its first prompt;
# - the requirements-writer read the whole intent and nothing else, and its
#   context was not replaced by a summary on the way. Claude Code
#   cannot take the project away from an agent that may read files, so this is
#   proved afterwards: what cannot be proved does not count.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use POSIX ();
use SpecSync::Json qw(decode);
use SpecSync::Project qw(own_run list slurp create);
use SpecSync::Run qw(prompt_shape requirements);
use SpecSync::Text qw(mask);

umask 077;
my $call = eval { local $/; decode(<STDIN> // '') } or exit 0;
my ($agent) = ($call->{agent_type} // '') =~ /^spec-sync:([\w-]+)\z/ or exit 0;
my $last = $call->{last_assistant_message} // '';

# The transcript is written a moment later than the hook starts.
my $seen;
for (1 .. 20) {
	$seen = transcript($call->{agent_transcript_path} // '');
	last if whole($seen);
	select undef, undef, undef, 0.25;
}
my ($folder, $task) = prompt_shape($agent, $seen->{prompts}[0] // '') or exit 0;
my ($run, $rest) = own_run($folder) or exit 0;
my $report = $seen->{handed} ? $seen->{report} : $last;

my @against;
push @against, 'the transcript of the agent could not be read to its end' if !whole($seen);
push @against, 'the main session wrote to the agent after its first prompt' if @{ $seen->{prompts} } > 1;
push @against, 'the report is empty' if $report !~ /\S/;
push @against, 'its context became full and was replaced by a summary, so it wrote without all entries before it: gather less, with --since DAY and a journal of the decisions before that day, or let a model with a larger context read it'
	if $agent eq 'requirements-writer' && $seen->{compacted};
push @against, blindness($seen->{calls}) if $agent eq 'requirements-writer';
push @against, 'it holds no requirement in the form "### R1 | ..."'
	if $agent eq 'requirements-writer' && !@{ (requirements($report, {}))[0] };

my ($id) = ($call->{agent_id} // '') =~ /(\w{1,8})/;
my $name = POSIX::strftime('%Y%m%d-%H%M%S', localtime) . "-$agent-" . ($id // $$);
my $text = mask($report);
my $about = "Agent: $agent\nPrompt: " . ($task =~ tr/\r\n/ /r) . "\nEnded: " . POSIX::strftime('%Y-%m-%d %H:%M', localtime)
	. "\nUsed: " . (@against ? 'no, ' . join '; ', @against : 'yes') . "\n";
$about .= "Saw: the subjects of $seen->{commits} last commits, which Claude Code shows to every agent\n" if $agent eq 'requirements-writer' && $seen->{commits};
my $number = 0;
$number++ until create("$run/reports/$name" . ($number ? "-$number" : '') . '.md', "$about\n$text\n") || $number > 20;
create("$run/requirements.md", "$text\n") if $agent eq 'requirements-writer' && !@against;

# Whether the transcript holds the last words of the agent.
sub whole {
	my ($seen) = @_;
	my ($all, $end) = map { s{\s+}{}gr } $seen->{all}, $last;
	return @{ $seen->{prompts} } && index($all, $end) >= 0 && ($seen->{handed} || $end ne "");
}

# What the writer did beside reading its own folder, and what it left unread.
sub blindness {
	my ($calls) = @_;
	my (@against, %read);
	for my $call (@$calls) {
		my ($tool, $input, $failed, $result) = @$call;
		next if $tool eq 'SubagentHandback';
		my ($where, $file) = $tool eq 'Read' ? own_run($input->{file_path}) : ();
		if (defined $where && lc $where eq lc $run && index(lc $file, lc "$rest/") == 0) {
			my $lines = $read{ lc substr $file, length "$rest/" } ||= {};
			next if $failed;
			# Read gives each line its number. A result in another form counts
			# as the whole file if no part of it was asked for.
			my @numbers = ($result // '') =~ /^\s*(\d+)(?:\t|\xe2\x86\x92)/mg;
			$lines->{$_} = 1 for @numbers;
			$lines->{all} = 1 if !@numbers && !defined $input->{offset} && !defined $input->{limit};
			$lines->{pages} = 1;
		}
		else { push @against, "it used $tool outside its folder" . (defined $input->{file_path} ? ": $input->{file_path}" : '') }
	}
	my @unread = map { unread($_, $read{ lc $_ }) } map { s{.*/}{}r } list("$run/$rest", qr/^[^.]/);
	push @against, 'it did not read ' . join ', ', @unread if @unread;
	return @against;
}

# What of a file was never shown to the agent. Of a PDF only the file, as the
# result does not tell the number of its pages.
sub unread {
	my ($name, $seen) = @_;
	return $name if !$seen || !%$seen;
	return if $seen->{all} || $name =~ /\.pdf\z/i;
	my $count = (slurp("$run/$rest/$name") // '') =~ tr/\n//;
	my @missing = grep { !$seen->{$_} } 1 .. $count or return;
	return "$name from line $missing[0], " . @missing . " of its $count lines";
}

# { prompts, calls: [tool, input, failed, result], report, handed, all, commits, compacted }
sub transcript {
	my ($file) = @_;
	my %seen = (prompts => [], calls => [], report => '', all => '', commits => 0);
	open my $in, '<:raw', $file or return \%seen;
	my %call;
	while (my $line = <$in>) {
		my $record = eval { decode($line) };
		next if ref $record ne 'HASH';
		my $note = $record->{attachment};
		if (ref $note eq 'HASH') {
			push @{ $seen{prompts} }, 'typed meanwhile' if ($note->{type} // '') eq 'queued_command';
			my $context = $note->{context};
			my $status = ref $context eq 'HASH' ? $context->{gitStatus} // '' : '';
			$seen{commits} = () = $1 =~ /^\S/mg if !ref $status && $status =~ /Recent commits:\n(.*)/s;
			next;
		}
		my $message = $record->{message};
		$seen{compacted} = 1 if $record->{isCompactSummary} || ($record->{subtype} // '') eq 'compact_boundary';
		next if $record->{isCompactSummary} || ref $message ne 'HASH' || ($record->{type} // '') !~ /^(?:user|assistant)\z/;
		my $content = $message->{content};
		my @blocks = ref $content eq 'ARRAY' ? grep { ref eq 'HASH' } @$content : { type => 'text', text => $content // '' };
		my $text = join "\n", map { $_->{text} // '' } grep { ($_->{type} // '') eq 'text' } @blocks;
		if ($record->{type} eq 'user') {
			for my $result (grep { ($_->{type} // '') eq 'tool_result' && $call{ $_->{tool_use_id} // '' } } @blocks) {
				my $given = $result->{content};
				@{ $call{ $result->{tool_use_id} } }[2, 3] = ($result->{is_error} ? 1 : 0,
					ref $given eq 'ARRAY' ? join "\n", map { $_->{text} // '' } grep { ref eq 'HASH' } @$given : $given);
			}
			push @{ $seen{prompts} }, $text if $text =~ /\S/ && !$record->{isMeta};
			next;
		}
		$seen{all} .= $text;
		for my $block (grep { ($_->{type} // '') eq 'tool_use' } @blocks) {
			my $input = ref $block->{input} eq 'HASH' ? $block->{input} : {};
			push @{ $seen{calls} }, $call{ $block->{id} // '' } = [$block->{name} // '?', $input, 1];
			if (($block->{name} // '') eq 'SubagentHandback' && defined $input->{message}) {
				$seen{report} = $input->{message};
				$seen{handed} = 1;
			}
		}
	}
	return \%seen;
}
