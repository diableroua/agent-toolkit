package SpecSync::Run;

# What the agents of one run have reported so far. Each report is a file that
# the hook wrote word for word. Only those marked as used count.

use strict;
use warnings;
use Exporter 'import';
use SpecSync::Json qw(decode);
use SpecSync::Project qw(slurp list);

our @EXPORT_OK = qw(prompt_shape ids_of requirements state);

my $ID = qr/[RS]\d+/;

# The only prompts these agents may get: the lines that the scripts print.
# Returns the folder and the rest, or nothing.
sub prompt_shape {
	my ($agent, $prompt) = @_;
	my ($folder, $rest) = $prompt =~ /\A\s*Material: (\S[^\r\n]*?)\s*(?:\r?\n(.*?)\s*)?\z/s or return;
	$rest //= '';
	my $run = qr/run-\d{8}-\d{6}-\w{4}/;
	return if $folder !~ ($agent eq 'requirements-writer' ? qr{[/\\]$run[/\\]intent-\w{8}\z} : qr{[/\\]$run\z});
	my $allowed = {
		'requirements-writer' => qr/\A\z/,
		'requirement-checker' => qr/\ARequirements: R\d+(?:, R\d+)*\z/,
		'surplus-finder' => qr/\A\z/,
		'refuter' => qr/\AFindings: $ID(?:, $ID)*\z/,
	}->{$agent} or return;
	return $rest =~ $allowed ? ($folder, $rest) : ();
}

sub ids_of { return $_[0] =~ /\b($ID)\b/g }

# The parts of a text that begin with "### ID | ...": [id, rest of the line, body].
sub entries {
	my ($text) = @_;
	my @entries;
	for my $line (split /^/, $text) {
		if ($line =~ /^#{2,4}\s+\**($ID)\b\**\s*[|.:\x2d]?\s*(.*?)\s*$/) { push @entries, [$1, $2, ''] }
		elsif ($line =~ /^#{1,3}\s/) { push @entries, ['', '', ''] }
		elsif (@entries) { $entries[-1][2] .= $line }
	}
	return grep { $_->[0] ne '' } @entries;
}

# Returns the requirements of a text in their order, and what is wrong with
# them: a source that does not exist or is no decision, or a decision
# "replaced" by an older one.
sub requirements {
	my ($text, $sources) = @_;
	my (@requirements, @wrong, %seen);
	for (entries($text)) {
		my ($id, $title, $body) = @$_;
		next if $id !~ /^R/;
		push @wrong, "$id is there twice" if $seen{$id}++;
		my ($from) = $body =~ /^\s*[-*]*\s*\**From:?\**:?\s*(.*)$/m;
		my ($replaces) = $body =~ /^\s*[-*]*\s*\**Replaces:?\**:?\s*(.*)$/m;
		my @from = ($from // '') =~ /\b([MDJ]\d+)\b/g;
		my @replaced = ($replaces // '') =~ /\b([MDJ]\d+)\b/g;
		push @wrong, "$id names no source" if !@from;
		push @wrong, map { "$id names the source $_, which does not exist" } grep { !$sources->{$_} } @from, @replaced;
		push @wrong, "$id has no check" if $body !~ /^\s*[-*]*\s*\**Checks?\b/m;
		push @wrong, "$id comes only from $from[0], which the user left by going back" if @from && !grep { !($sources->{$_} || {})->{left} } @from;
		my @times = sort { $b <=> $a } grep { defined } map { $sources->{$_}{time} } grep { $sources->{$_} } @from;
		push @wrong, map { "$id lets an older source replace the newer $_" }
			grep { @times && defined $sources->{$_}{time} && $sources->{$_}{time} > $times[0] } grep { $sources->{$_} } @replaced;
		push @requirements, { id => $id, title => $title, from => \@from };
	}
	return (\@requirements, \@wrong);
}

sub report {
	my ($file) = @_;
	my ($head, $body) = split /\n\n/, slurp($file) // '', 2;
	my %report = (file => $file, body => $body // '', $head =~ /^(\w+): (.*)$/mg);
	$report{used} = ($report{Used} // '') =~ /^yes/;
	return \%report;
}

# { project, spec, major } of a line like "project: met | spec: silent | minor".
sub verdict {
	my ($line) = @_;
	my ($project) = $line =~ /project:\s*\**\s*(met|partly|not met|cannot be checked)/i;
	my ($spec) = $line =~ /spec:\s*\**\s*(same|silent|differs|none)/i;
	return if !defined $project || !defined $spec;
	return { project => lc $project, spec => lc $spec, major => $line =~ /\bmajor\b/i ? 1 : 0 };
}

sub state {
	my ($run) = @_;
	my $sources = eval { decode(slurp("$run/sources.json")) } || {};
	my @reports = map { report($_) } list("$run/reports", qr/\.md\z/);
	my $text = slurp("$run/requirements.md");
	my ($requirements, $wrong) = defined $text ? requirements($text, $sources) : ([], []);
	my %state = (reports => \@reports, sources => $sources, requirements => $requirements, wrong => $wrong,
		written => defined $text, checks => slurp("$run/checks.md"), tried => {}, verdicts => {}, surplus => [], refuted => {}, settle => []);
	for my $report (grep { $_->{used} } @reports) {
		my @entries = entries($report->{body});
		if ($report->{Agent} eq 'requirement-checker') {
			$state{tried}{$_}++ for my @asked = ids_of($report->{Prompt} // '');
			my %asked = map { $_ => 1 } @asked;
			for (grep { $asked{ $_->[0] } } @entries) {
				my $verdict = verdict($_->[1]) or next;
				$state{verdicts}{ $_->[0] } = { %$verdict, settle => settle($_->[2]) };
			}
		}
		elsif ($report->{Agent} eq 'surplus-finder') {
			$state{searched} = 1;
			$state{surplus} = [map {
				my ($kind) = $_->[1] =~ /(nobody asked|only in the spec|sources contradict)/i;
				{ id => $_->[0], kind => lc($kind // 'sources contradict'), major => $_->[1] =~ /\bmajor\b/i ? 1 : 0,
					title => $_->[1] =~ s/.*\|\s*//r, settle => settle($_->[2]) };
			} grep { $_->[0] =~ /^S/ } @entries];
		}
		elsif ($report->{Agent} eq 'refuter') {
			$state{tried}{"refute $_"}++ for ids_of($report->{Prompt} // '');
			for (@entries) {
				my ($answer) = $_->[1] =~ /\b(confirmed|refuted|unproved)\b/i or next;
				my ($now) = $_->[2] =~ /^\W*Now:\**\s*(.*)$/m;
				$state{refuted}{ $_->[0] } = { answer => lc $answer, now => defined $now ? verdict($now) : undef };
			}
		}
	}
	return \%state;
}

sub settle { return $_[0] =~ /^\W*Would settle:\**\s*(.*\S)/m ? $1 : undef }

1;
