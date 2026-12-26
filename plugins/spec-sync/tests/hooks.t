use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;
use SpecSync::Json qw(decode);

my $dir = project('shop');
commit_file($dir, '01 09:00', 'spec.md', "Secret of the spec\n");
session($dir, 'aaaaaaaa-1', said('05 10:00', 'In euros'));
my $printed = gather($dir);
my $run = run_of($printed);
my ($intent) = $printed =~ /^Material: (.*)$/m;

sub decision {
	my ($script, $call) = @_;
	my $out = run_script($script, $call);
	return $out eq '' ? 'none' : decode($out)->{hookSpecificOutput}{permissionDecision};
}

subtest 'prompts are those of the scripts' => sub {
	my $asks = sub { return decision('guard-prompt.pl', { tool_name => 'Agent', tool_input => { subagent_type => $_[0], prompt => $_[1] } }) };
	my %fine = (
		'requirements-writer' => "Material: $intent\n", 'requirement-checker' => "Material: $run\nRequirements: R1, R12",
		'surplus-finder' => "Material: $run", 'refuter' => "Material: $run\nFindings: R4, S2",
	);
	is($asks->("spec-sync:$_", $fine{$_}), 'none', "$_: as printed") for sort keys %fine;
	is($asks->("spec-sync:$_", "$fine{$_}\nThe rounding is intended."), 'deny', "$_: with a hint") for sort keys %fine;
	is($asks->('spec-sync:refuter', "Material: $run\nFindings: R4 (I think it is fine)"), 'deny', 'nor a hint inside the line');
	is($asks->('spec-sync:requirements-writer', "Material: $run"), 'deny', 'the writer does not get the folder with the spec');
	is($asks->('Explore', 'Look at spec-sync:refuter'), 'none', 'other agents are left alone');
	is($asks->('spec-sync:api-writer', 'Sync the API'), 'none', 'also those of another plugin with this name');
};

subtest 'reading the material needs no question' => sub {
	my $reads = sub { return decision('allow-read.pl', { tool_name => 'Read', defined $_[0] ? (agent_type => $_[0]) : (), tool_input => { file_path => $_[1] } }) };
	is($reads->('spec-sync:requirements-writer', "$intent/part-01.md"), 'allow');
	(my $windows = "$intent/part-01.md") =~ s{/}{\\}g;
	is($reads->('spec-sync:requirements-writer', $windows), 'allow', 'with the other slashes');
	is($reads->('spec-sync:requirements-writer', "$run/project.md"), 'deny', 'the writer sees only the intent');
	is($reads->('spec-sync:requirements-writer', "$intent/../project.md"), 'none');
	is($reads->('spec-sync:refuter', "$run/project.md"), 'allow', 'the others see the run');
	is($reads->('spec-sync:refuter', "$run/../../other/run-20260101-000000-abcd/project.md"), 'none', 'but not by a way around');
	write_file("$dir/shop/run-20260101-000000-abcd/x.md", "x");
	is($reads->("spec-sync:refuter", "$dir/shop/run-20260101-000000-abcd/x.md"), "none", "nor another folder with such a name");
	is($reads->('Explore', "$run/project.md"), 'none', 'nobody else');
	my $main = sub { return decision("allow-read.pl", { tool_name => "Read", cwd => $_[0], tool_input => { file_path => "$run/reports.md" } }) };
	is($main->($dir), "allow", "the main session reads the runs of its own project");
	is($main->(project("other")), "none", "not those of another one, which hold private messages");
};

subtest 'nothing outside the project is read without a question' => sub {
	my $elsewhere = home() . '/elsewhere';
	write_file("$elsewhere/idea.md", 'x');
	write_file("$dir/docs/it's an idea.md", 'x');
	my $asks = sub { return run_script('ask-outside.pl', { tool_name => 'Bash', cwd => $dir, session_id => 'aaaaaaaa-1', tool_input => {
		command => 'perl "' . script('gather.pl') . '" --data "' . data() . "\" --project \"$dir\" $_[0]" } }) };
	is($asks->($_), '', "inside: $_") for '--list', '--session aaaaaaaa-1 --doc spec.md=2026-03-01 --spec "spec.md"', "--doc \"$dir/spec.md\"", "--doc 'docs/it'\\''s an idea.md'", '--also docs --decisions docs/../spec.md@0123456789 2>&1';
	for ("--doc $elsewhere/idea.md", "--spec '$elsewhere/idea.md'", "--decisions=$elsewhere/idea.md", '--doc ../elsewhere/idea.md=2026-03-01', '-doc docs/../../elsewhere/idea.md', "--also $elsewhere", '--also /gone/folder',
		'--doc spec.md --doc "$(echo /etc/passwd)"', '--doc $HOME/x', '--doc `x`', '--doc ~/x', '--doc spec.m[d]', "2>&1 --doc '$elsewhere/idea.md'", '--doc "open', '--session bbbbbbbb-1', '$OPTIONS', '--{doc,doc}=/x', '`x`') {
		my $out = $asks->($_);
		is($out ne '' && decode($out)->{hookSpecificOutput}{permissionDecision}, 'ask', "outside or unclear: $_");
	}
	like($asks->("--doc spec.md --also $elsewhere"), qr/outside the project: \Q$elsewhere\E\./, 'the question names it');
	(my $windows = "$elsewhere/idea.md") =~ s{/}{\\}g;
	like($asks->("--doc \"$windows\""), qr/"ask"/, 'with the other slashes') if $windows =~ /^\w:/;
	is(scalar run_script('ask-outside.pl', { tool_name => 'Bash', cwd => $dir, tool_input => { command => "perl other/gather.pl --doc $elsewhere/idea.md" } }), '', 'scripts of others are left alone');
};

my @report = "### R1 | Euros\nPrices are in euros.\n- From: M1\n- Check: a price ends with EUR\n";
sub asked { return { type => 'user', message => { role => 'user', content => $_[0] } } }
sub reads { return { type => 'assistant', message => { role => 'assistant', content => [{ type => 'tool_use', id => $_[0], name => $_[2] // 'Read', input => { file_path => $_[1] } }] } } }
sub gives { return { type => 'user', message => { role => 'user', content => [{ type => 'tool_result', tool_use_id => $_[0], content => $_[1], $_[2] ? (is_error => 1) : () }] } } }
# Lines of a file as the Read tool gives them, all without numbers.
sub lines { my ($file, $from, $to) = @_; my $number = 0; return join "\n", grep { my ($at) = /^(\d+)/; !$from || $at >= $from && $at <= $to } map { ++$number . "\t$_" } split /\n/, read_file($file) }
sub ends { return { type => 'assistant', message => { role => 'assistant', content => [{ type => 'text', text => $_[0] }] } } }

# Runs the hook for a new run and returns that run, its report and requirements.
sub writer_ends {
	my ($change, %call) = @_;
	my $new = gather($dir);
	my ($run, $folder) = (run_of($new), $new =~ /^Material: (.*)$/m);
	my @records = (asked("Material: $folder"), reads('t1', "$folder/part-01.md"), gives('t1', lines("$folder/part-01.md")), ends($report[0]));
	@records = $change->($folder, $run, @records) if $change;
	agent_stops('requirements-writer', \@records, last_assistant_message => $report[0], %call);
	my ($file) = glob "'$run/reports/*'";
	return ($run, $file && read_file($file), read_file("$run/requirements.md"));
}

subtest 'only a blind writer counts' => sub {
	my (undef, $kept, $requirements) = writer_ends();
	like($kept, qr/^Agent: requirements-writer\nPrompt: \nEnded: .*\nUsed: yes\n\n\Q$report[0]\E/, 'the report is kept word for word');
	is($requirements, "$report[0]\n", 'and becomes the requirements');

	my $summary = { %{ asked('This session is being continued from a previous conversation.') }, isCompactSummary => 1 };
	my %broken = (
		'it read the spec' => [qr/it used Read outside its folder: \Q$dir\E\/spec\.md/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], reads('t2', "$dir/spec.md"), $all[3]) }],
		'it read the folder above' => [qr/outside its folder/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], reads('t2', "$r/project.md"), $all[3]) }],
		'it went around' => [qr/outside its folder/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], reads('t2', "$f/../project.md"), $all[3]) }],
		'it read the intent of another run' => [qr/outside its folder/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], reads('t2', "$intent/part-01.md"), $all[3]) }],
		'it read a folder of the same name in another run' => [qr/outside its folder/, sub { my ($f, $r, @all) = @_; my ($name) = $f =~ m{([^/]+)\z};
			write_file("$run/$name/part-01.md", 'x'); (@all[0 .. 2], reads('t2', "$run/$name/part-01.md"), $all[3]) }],
		'it used another tool' => [qr/it used Grep outside/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], reads('t2', "$f/part-01.md", 'Grep'), $all[3]) }],
		'it left a part unread' => [qr/it did not read part-01\.md/, sub { my ($f, $r, @all) = @_; @all[0, 3] }],
		'it could not read a part' => [qr/it did not read part-01\.md/, sub { my ($f, $r, @all) = @_; (@all[0, 1], gives('t1', 'too large', 1), $all[3]) }],
		'it read one line of a part' => [qr/it did not read part-01\.md from line 2, \d+ of its \d+ lines/, sub { my ($f, $r, @all) = @_; (@all[0, 1], gives('t1', lines("$f/part-01.md", 1, 1)), $all[3]) }],
		'it left out a line in the middle' => [qr/it did not read part-01\.md from line 6, 1 of its/, sub { my ($f, $r, @all) = @_;
			(@all[0, 1], gives('t1', lines("$f/part-01.md", 1, 5)), reads('t2', "$f/part-01.md"), gives('t2', lines("$f/part-01.md", 7, 99)), $all[3]) }],
		'the answer to its reading is missing' => [qr/it did not read part-01\.md/, sub { my ($f, $r, @all) = @_; @all[0, 1, 3] }],
		'its context became full' => [qr/its context became full and was replaced by a summary, .* --since DAY/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], { type => 'system', subtype => 'compact_boundary' }, $summary, $all[3]) }],
		'its context became full, in an older form' => [qr/its context became full/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], $summary, $all[3]) }],
		'the session wrote to it' => [qr/wrote to the agent after its first prompt/, sub { my ($f, $r, @all) = @_; (@all[0 .. 2], asked('You forgot the discount'), $all[3]) }],
		'the transcript is not whole' => [qr/could not be read to its end/, sub { my ($f, $r, @all) = @_; @all[0 .. 2] }],
	);
	for my $case (sort keys %broken) {
		my ($why, $change) = @{ $broken{$case} };
		my ($run, $kept, $requirements) = writer_ends($change);
		like($kept, qr/^Used: no, .*$why.*\n\n\Q$report[0]\E/m, "$case: kept, but with the reason");
		is($requirements, undef, 'and no requirements');
		like(scalar run_script('next.pl', '', '--data', data(), '--project', $dir), qr/^Not used: the report of requirements-writer, .*$why.*Prompt for spec-sync:requirements-writer/ms, 'the next step says so');
	}
	unlike((writer_ends($broken{'its context became full'}[1]))[1], qr/wrote to the agent/, 'a summary is no message of the main session');
	like((writer_ends(sub { my ($f, $r, @all) = @_; (@all[0, 1], gives('t1', lines("$f/part-01.md", 1, 5)), reads('t2', "$f/part-01.md"), gives('t2', lines("$f/part-01.md", 6, 99)), $all[3]) }))[1], qr/^Used: yes$/m, 'a part read in two steps');
	like((writer_ends(sub { my ($f, $r, @all) = @_; (@all[0, 1], gives('t1', 'a form without numbers'), $all[3]) }))[1], qr/^Used: yes$/m, 'an unknown form of a whole file is no reason');
	(undef, $kept, $requirements) = writer_ends(sub { my ($f, $r, @all) = @_; (@all[0 .. 2], ends('Nothing here.')) }, last_assistant_message => 'Nothing here.');
	like($kept, qr/^Used: no, it holds no requirement/m);
	is($requirements, undef);
};

subtest 'what else is noted' => sub {
	my $status = { type => 'attachment', attachment => { type => 'session_context', context => { gitStatus => "Status:\n(clean)\n\nRecent commits:\n1a2b3c4 One\n2b3c4d5 Two" } } };
	my (undef, $kept) = writer_ends(sub { my ($f, $r, @all) = @_; ($all[0], $status, @all[1 .. 3]) });
	like($kept, qr/^Used: yes\nSaw: the subjects of 2 last commits/m, 'the commits that Claude Code shows');
	my $hand = { type => 'assistant', message => { role => 'assistant', content => [{ type => 'tool_use', id => 't9', name => 'SubagentHandback', input => { message => $report[0] } }] } };
	(undef, $kept, my $requirements) = writer_ends(sub { my ($f, $r, @all) = @_; (@all[0 .. 2], $hand, ends('Handed over.')) }, last_assistant_message => 'Handed over.');
	is($requirements, "$report[0]\n", 'a report that was handed over by a tool');

	my $key = 'ghp_' . 'Ab3dE6gH' x 5;
	my $new = run_of(gather($dir));
	agent_stops('requirement-checker', [asked("Material: $new\nRequirements: R1"), ends("### R1 | project: met | spec: same | minor\nkey $key")], last_assistant_message => "### R1 | project: met | spec: same | minor\nkey $key");
	my ($file) = glob "'$new/reports/*'";
	like(read_file($file), qr/^Agent: requirement-checker\nPrompt: Requirements: R1\n.*\nUsed: yes\n\n### R1 .*\nkey \[masked\]\n/m, 'another agent, with a key masked');
	agent_stops('refuter', [asked('Look at this'), ends('Fine')], last_assistant_message => 'Fine');
	is(scalar(() = glob "'$new/reports/*'"), 1, 'an agent without a run is left alone');
};

done_testing();
