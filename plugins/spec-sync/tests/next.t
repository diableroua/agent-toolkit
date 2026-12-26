use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;
use SpecSync::Run qw(requirements);

my $dir = project('shop');
sub next_step { return scalar run_script('next.pl', $_[1] // '', '--data', data(), '--project', $dir, @_[2 .. $#_]) }
sub save { my ($as, $text) = @_; return scalar run_script('save.pl', $text, '--data', data(), '--project', $dir, '--as', $as) }
sub prompts { return $_[0] =~ /^Prompt for spec-sync:([\w-]+), exactly:\nMaterial: .*\n(?:(.+)\n)?/mg }

sub requirement {
	my ($number, $title, %more) = @_;
	return "### R$number | $title\nText.\n- From: " . ($more{from} // 'M1') . "\n- Check: something\n" . ($more{replaces} ? "- Replaces: $more{replaces}\n" : '') . "\n";
}

subtest 'later decisions replace earlier ones, never the other way' => sub {
	my $sources = { D1 => { time => 100 }, M1 => { time => 200 }, M2 => { time => 300 }, J1 => {} };
	my $wrong = sub { return (requirements(join('', @_), $sources))[1] };
	is_deeply($wrong->(requirement(1, 'x', from => 'M2, D1', replaces => 'M1 (dollars)')), [], 'a later message over an earlier one');
	is_deeply($wrong->(requirement(1, 'x', from => 'M1', replaces => 'D1')), [], 'and over a document');
	is_deeply($wrong->(requirement(1, 'x', from => 'D1, M1', replaces => 'M2')), ['R1 lets an older source replace the newer M2']);
	is_deeply($wrong->(requirement(1, 'x', from => 'J1', replaces => 'M2')), [], 'a journal has days of its own');
	is_deeply($wrong->(requirement(1, 'x', from => 'M7')), ['R1 names the source M7, which does not exist']);
	$sources->{M3} = { time => 400, left => 1 };
	is_deeply($wrong->(requirement(1, 'x', from => 'M3')), ['R1 comes only from M3, which the user left by going back']);
	is_deeply($wrong->(requirement(1, 'x', from => 'M3, M1')), [], 'it may be named beside another');
	is_deeply($wrong->("### R1 | x\nText\n", requirement(1, 'again')), ['R1 names no source', 'R1 has no check', 'R1 is there twice']);
	is_deeply([map { $_->{id} } @{ (requirements("## **R1**: a\n- **From:** M1\n#### R2 - b\n### Other\n", $sources))[0] }], ['R1', 'R2'], 'small differences of form do not lose one');
};

subtest 'from the first step to the differences' => sub {
	like(next_step(), qr/^There is no run\. Start with gather\.pl\.$/m);
	session($dir, 'aaaaaaaa-1', said('05 10:00', 'In euros'), said('06 10:00', 'Round down'));
	my $run = run_of(gather($dir));
	is_deeply([prompts(next_step())], ['requirements-writer', undef], 'first the writer');

	write_file("$run/requirements.md", join '', map { requirement($_, "Title $_", $_ == 3 ? (from => 'M1', replaces => 'M2') : ()) } 1 .. 17);
	my $out = next_step();
	like($out, qr/^Requirements: 17\n.*^Doubtful: R3 lets an older source replace the newer M2$/ms);
	is_deeply([prompts($out)], ['requirement-checker', 'Requirements: ' . join(', ', map { "R$_" } 1 .. 15), 'requirement-checker', 'Requirements: R16, R17', 'surplus-finder', undef],
		'then each requirement goes to one checker');

	report($run, 'requirement-checker', 'Requirements: ' . join(', ', map { "R$_" } 1 .. 15), join "\n",
		'### R1 | project: met | spec: same | minor | Title 1',
		'### R2 | project: met | spec: silent | minor | Title 2',
		'### R3 | project: not met | spec: same | major | Title 3',
		'### R4 | project: partly | spec: differs | major | Title 4',
		'### R5 | project: cannot be checked | spec: same | major | Title 5', '- Would settle: `make total`',
		'### R6 | project: **not met** | spec: same | major | Title 6',
		'### R7 | project: met | spec: differs | major | Title 7',
		'### R8 | fine', (map { "### R$_ | project: met | spec: same | minor | Title $_" } 9 .. 15),
		'### R16 | project: not met | spec: same | major | not asked of this one');
	report($run, 'requirement-checker', 'Requirements: R16, R17', "### R16 | project: not met | spec: same | major | x\n### R17 | project: not met | spec: same | major | x", 'no, the main session wrote to the agent');
	report($run, 'surplus-finder', '', "### S1 | nobody asked | major | Mails\n- Evidence: x\n### S2 | sources contradict | minor | Port\n### S3 | only in the spec | minor | Export\n### S4 | nobody asked | minor | Colours\n## Looked at\nall");
	$out = next_step();
	is_deeply([prompts($out)], ['requirement-checker', 'Requirements: R8, R16, R17'], 'who has no verdict from an agent that counts is asked again');
	like($out, qr/^Not used: the report of requirement-checker, the main session wrote/m);

	report($run, 'requirement-checker', 'Requirements: R8, R16, R17', "### R16 | project: met | spec: same | minor | x\n### R17 | project: met | spec: same | minor | x");
	$out = next_step();
	like($out, qr/^- R5: `make total`$/m, 'then the checks that only the main session can run');
	is_deeply([prompts($out)], []);
	like(save('checks', "R5: make total\n12 EUR, password=hunter2x\n"), qr/^Saved/);
	is(read_file("$run/checks.md"), "R5: make total\n12 EUR, password=[masked]\n", 'kept, masked');

	is_deeply([prompts(next_step())], ['refuter', 'Findings: R3, R4, R5, R6, R7, S1'], 'the refuter gets every serious finding and what was checked, the main session does not choose');
	report($run, 'refuter', 'Findings: R3, R4, R5, R6, R7, S1', "### R3 | confirmed\n- Because: x\n### R4 | refuted\n- Because: x\n### R5 | confirmed\n- Now: project: met | spec: same | minor\n"
		. "### R6 | unproved\n- Because: x\n### R7 | confirmed\n- Now: project: met | spec: silent | minor\n### S1 | confirmed\n");
	$out = next_step();
	like($out, qr/^Without a difference: 11 of 17 /m, 'met and in the spec');
	like($out, qr/^- R3 major, .* \| Title 3 \| from M1 of 2026-03-05$/m, "with the day of the words it comes from");
	like($out, qr/^Refuted, so left out: R4$/m);
	my %groups = $out =~ /^([A-G])\. .*\n((?:- .*\n)+)/mg;
	is_deeply({ map { $_ => [$groups{$_} =~ /^- (\w+) (\w+)/mg] } keys %groups },
		{ A => ['R2', 'minor', 'R7', 'minor'], B => ['R3', 'major', 'S3', 'minor'], C => ['S1', 'major', 'S4', 'minor'], D => ['S2', 'minor'], F => ['R6', 'major'], G => ['R8', 'minor'] },
		'each difference is in its group, the serious ones first');
	like($out, qr/Show the differences to the user now/);
	like(read_file("$run/reports.md"), qr/### R1 \|.*wrote to the agent.*### S1 \|.*### R4 \| refuted/s, 'all reports stand in one file for the user, unused ones too');

	save('differences', "first\n");
	save('differences', "second\n");
	is(read_file("$run/differences.md"), "second\n", 'the list as it was shown last');
	save('answers', "1 documents\n");
	save('answers', "2 drop\n");
	is(read_file("$run/answers.md"), "1 documents\n\n2 drop\n", 'answers come in several messages');
	like(save('requirements', 'mine'), qr/^Usage/, 'the requirements are not for the main session to write');
	like(next_step(0, '', '--run', home()), qr/There is no run/, 'only folders of the plugin');
};

subtest 'many findings go to several refuters' => sub {
	my $run = run_of(gather($dir));
	write_file("$run/requirements.md", join '', map { requirement($_, "Title $_") } 1 .. 17);
	report($run, 'requirement-checker', 'Requirements: ' . join(', ', map { "R$_" } 1 .. 17), join "\n", map { "### R$_ | project: not met | spec: same | major | x" } 1 .. 17);
	report($run, 'surplus-finder', '', '### S1 | nobody asked | major | Mails');
	is_deeply([prompts(next_step())], ['refuter', 'Findings: ' . join(', ', map { "R$_" } 1 .. 15), 'refuter', 'Findings: R16, R17, S1'], 'as many as the checkers get');
	report($run, 'refuter', 'Findings: ' . join(', ', map { "R$_" } 1 .. 15), join "\n", map { "### R$_ | confirmed" } 1 .. 15);
	is_deeply([prompts(next_step())], ['refuter', 'Findings: R16, R17, S1'], 'and the rest is still open when one has ended');
};

subtest 'nothing serious needs no refuter' => sub {
	my $run = run_of(gather($dir));
	write_file("$run/requirements.md", requirement(1, 'One'));
	report($run, 'requirement-checker', 'Requirements: R1', '### R1 | project: met | spec: same | major | One');
	report($run, 'surplus-finder', '', 'Nothing found.');
	like(next_step(), qr/^Without a difference: 1 of 1 .*Show the differences/ms, 'also when the requirement itself is important');
};

done_testing();
