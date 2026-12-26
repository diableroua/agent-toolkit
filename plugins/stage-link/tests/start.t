use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

sub start {
	my ($dir, %more) = @_;
	my $answer = hook('start', $dir, hook_event_name => 'SessionStart', source => 'startup', %more);
	return $answer->{broken} // $answer->{additionalContext} // '';
}

# Only where the work stands, without the rule that every new session gets.
sub state_of { my $text = start(@_); $text =~ s/\Astage-link: this project is developed by a process[^\n]*\n?//; return $text }

my $installed = "$ENV{CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json";
sub installed {
	my ($version, $project) = @_;
	write_file($installed, JSON::PP->new->encode({ version => 2, plugins => { 'superpowers@market' => [{ scope => $project ? 'project' : 'user', $project ? (projectPath => $project) : (), version => $version }] } }));
}

subtest 'the one question' => sub {
	installed($StageLink::Stages::TESTED);
	settings('', 'settings', superpowers => 0);
	my $dir = repo(superpowers => undef);
	my $text = start($dir);
	like($text, qr/nobody has decided yet/, 'is asked when the project has no answer, also when the user has the plugin switched off everywhere');
	like($text, qr/a small addition too, the first step is this one question, before files are changed/, 'also before a small change');
	unlike($text, qr/plugin install/, 'nothing is installed twice');
	for my $alone (['CLAUDE_CODE_ENTRYPOINT', 'sdk-cli'], ['CLAUDE_CODE_ENTRYPOINT', 'sdk-ts'], ['CLAUDE_CODE_ENTRYPOINT', 'sdk-py'], ['CI', 'true']) {
		local $ENV{ $alone->[0] } = $alone->[1];
		is(start($dir), '', "nobody can answer: @$alone");
	}
	{ local $ENV{CLAUDE_CODE_ENTRYPOINT} = 'cli'; like(start($dir), qr/nobody has decided/, 'a session in the terminal') }
	like($text, qr/By the process: `claude plugin enable superpowers\@market --scope project`, then the user starts a new session/, 'by the process');
	# "disable" alone writes nothing for a plugin that is off already.
	like($text, qr/Without: `claude plugin enable superpowers\@market --scope project && claude plugin disable superpowers\@market --scope project`/, 'without');
	is(start($dir, agent_id => 'a1'), '', 'not for an agent');
	{ local $ENV{STAGE_LINK} = 'off'; is(start($dir), '', 'not when switched off') }

	git($dir, '-c', 'user.email=other@example.com', 'commit', '-q', '--allow-empty', '-m', 'By another author');
	$text = start($dir);
	like($text, qr/Others have worked on this repository/, 'a shared repository');
	unlike($text, qr/superpowers\@market --scope project/, 'keeps the answer local');
	my $cloned = repo(superpowers => undef);
	git($cloned, 'config', 'user.email', 'me@example.com');
	like(start($cloned), qr/enable superpowers\@market --scope local/, 'so does one whose only author is somebody else');

	settings('', 'settings', superpowers => 1);
	$text = start(repo(superpowers => undef));
	like($text, qr/nobody has decided yet.*By the process: `claude plugin disable superpowers\@market --scope project && claude plugin enable superpowers\@market --scope project`/, 'Superpowers on for the user everywhere is no answer; "enable" alone would write nothing');
	like($text, qr/Without: `claude plugin disable superpowers\@market --scope project`;/, 'and "without" is one command');
	settings('', 'settings', superpowers => 0);

	settings($dir, 'settings.local', superpowers => 0);
	is(start($dir), '', 'after "without" there is nothing');
	settings($dir, 'settings.local', superpowers => 1);
	my $rule = start($dir);
	like($rule, qr/^stage-link: this project is developed by a process: design > plan > build > proof \(tasks marked in the plan\) > review > merge\. .*main gets no commit without/, 'after "by the process" its rule');
	unlike($rule, qr/\n/, 'and nothing else');
	is(start($dir, source => 'compact'), $rule, 'again after a compaction');
	is(start($dir, source => 'resume'), '', 'not when the session still has it');
	unlink "$dir/.claude/settings.local.json";
	settings($dir, 'settings', superpowers => 0);
	is(start($dir), '', 'an answer shared by the project counts too');

	unlink $installed;
	settings('', 'settings');
	like(start(repo(superpowers => undef)), qr/not installed for this project yet.*for this project only.*`claude plugin install superpowers\@$StageLink::Stages::MARKET --scope project && claude plugin enable superpowers\@$StageLink::Stages::MARKET --scope project`/, 'not installed: only for this project, as an install without a scope writes into the settings of the user');
	mkdir "$HOME/plain";
	is(start("$HOME/plain"), '', 'outside git');
	is_deeply(hook('start', $dir, cwd => undef), {}, 'a strange call stops nothing');
};

subtest 'an install belongs to its project' => sub {
	my ($first, $second) = (repo(), repo(superpowers => undef));
	(my $path = uc $first) =~ s{/}{\\}g;
	installed($StageLink::Stages::TESTED, $path);
	unlike(start($first), qr/not installed/, 'the project that has it');
	git($first, 'worktree', 'add', '-q', "$first tree", '-b', 'tree');
	settings("$first tree", 'settings.local', superpowers => 1);
	unlike(start("$first tree"), qr/not installed/, 'and its worktree');
	like(start($second), qr/not installed for this project yet.*By the process: `claude plugin install \S+ --scope project && claude plugin enable/, 'the second project installs it for itself');
	settings($second, 'settings', superpowers => 1);
	like(start($second, source => 'resume'), qr/not installed for it on this computer.*`claude plugin install superpowers\@market --scope project`/, 'a clone whose settings switch it on is told that it is missing');
	{ local $ENV{CLAUDE_CODE_ENTRYPOINT} = 'sdk-cli'; is(start($second, source => 'resume'), '', 'not when nobody can answer') }
	write_file("$second/.claude/settings.json", '{"enabledPlugins": {"superpowers@inline": true}}');
	is(start($second, source => 'resume'), '', 'one from --plugin-dir is not installed at all');
	unlink $installed;
};

subtest 'the home folder as a repository' => sub {
	my $home = repo(superpowers => undef);
	local $ENV{CLAUDE_CONFIG_DIR} = "$home/.claude";
	settings($home, 'settings', superpowers => 1);
	my $text = start($home);
	like($text, qr/nobody has decided yet/, 'the settings of the user are no answer');
	unlike($text, qr/superpowers\@market --scope project/, 'and the answer is not written into them');
	commit_file($home, 'x.js', "1\n");
	git($home, 'checkout', '-q', '-b', 'cart', 'HEAD~');
	commit_file($home, 'cart.js', "1\n" x 100);
	is(asked($home, 'git checkout main && git merge cart'), '', 'nor for a merge');
	settings($home, 'settings.local', superpowers => 1);
	like(asked($home, 'git checkout main && git merge cart'), qr/cart goes into main/, 'a local answer is one');
};

subtest 'an answer that does not reach this folder' => sub {
	my $dir = repo();
	git($dir, 'worktree', 'add', '-q', "$dir tree", '-b', 'tree');
	like(start("$dir tree"), qr/given in \Q$dir\E: by the process.*does not reach.*--scope local` in this folder carries it over/, 'a worktree');
	mkdir "$dir/sub";
	like(start("$dir/sub"), qr/given in \Q$dir\E.*Starting Claude Code in \Q$dir\E settles it/, 'a folder inside');
	settings($dir, 'settings.local', superpowers => 0);
	is(start("$dir tree"), '', 'nothing when it would change nothing');
	settings('', 'settings', superpowers => 1);
	{ local $ENV{CLAUDE_CODE_ENTRYPOINT} = 'sdk-cli'; is(start("$dir tree"), '', 'nor when nobody reads it') }
	like(start("$dir tree"), qr/without the process/, 'but it is said when Superpowers is on here against the answer');
	settings('', 'settings');
};

subtest 'where the branch stands' => sub {
	my $dir = repo();
	is(state_of($dir), '', 'nothing has begun');
	git($dir, 'checkout', '-q', '-b', 'cart');
	is(state_of($dir), '', 'an empty branch');
	told($dir, 'superpowers:brainstorming');
	like(state_of($dir), qr/Branch cart: begun: design; open: review\. |Branch cart: begun: design/, 'a design has begun');
	commit_file($dir, 'docs/specs/cart-design.md', "Design\n" x 70);
	told($dir, 'superpowers:writing-plans');
	commit_file($dir, 'docs/plans/cart.md', plan_text() . "### Task 2: More\n");
	told($dir, 'superpowers:executing-plans');
	commit_file($dir, 'cart.js', "1\n");
	write_file("$dir/.superpowers/sdd/cart/progress.md", "# Ledger\nTask 1: complete (x)\n");
	like(state_of($dir), qr/begun: build|unfinished: build \(ledger .*tasks complete: 1 of 2\).*To go on with: superpowers:subagent-driven-development/s, 'a build that broke off goes on');
	write_file("$dir/.superpowers/sdd/cart/progress.md", "# Ledger\nTask 1: complete (x)\nTask 2: complete (y)\n");
	for my $source (qw(startup resume compact clear)) {
		my $text = state_of($dir, source => $source);
		like($text, qr{design \(docs/specs/cart-design\.md\), plan \(docs/plans/cart\.md\), build \(3 commit\(s\)\)}, "$source: what is done, from the files");
		like($text, qr/tasks complete: 1 2 of 2/, 'how far the ledger is');
		like($text, qr/Next: change-review:review\./, 'and what comes next');
	}
	reviewed($dir, 'passed', 'main', 'cart');
	like(state_of($dir), qr/Next: superpowers:finishing-a-development-branch/, 'after the review the merge');
	git($dir, 'checkout', '-q', 'main');
	like(state_of($dir), qr/Branches at work: cart \(last stage begun: build\)/, 'seen from the default branch');
	git($dir, 'merge', '-q', 'cart');
	is(state_of($dir), '', 'not after the merge');
};

subtest 'what began before the branch' => sub {
	my $dir = repo();
	told($dir, 'superpowers:brainstorming');
	like(state_of($dir), qr/last stage begun in this session: design/, 'on the default branch, for the same session');
	is(state_of($dir, session_id => 's2'), '', 'not for another one');
	git($dir, 'checkout', '-q', '-b', 'cart');
	commit_file($dir, 'cart.js', "1\n" x 100);
	commit_file($dir, 'docs/plans/cart.md', "superpowers:executing-plans\n\n### Task 1\n");
	like(state_of($dir), qr/done: design, plan/, 'goes with the branch made from there');
	git($dir, 'checkout', '-q', 'main');
	commit_file($dir, 'other.js', "1\n");
	git($dir, 'checkout', '-q', '-b', 'late');
	commit_file($dir, 'late.js', "1\n" x 100);
	unlike(state_of($dir), qr/done: design|begun: design/, 'and not with one made from a later commit');
	git($dir, 'checkout', '-q', 'main');
	git($dir, 'branch', '-D', 'cart');
	sleep 1;
	git($dir, 'checkout', '-q', '-b', 'cart');
	commit_file($dir, 'again.js', "1\n" x 100);
	unlike(state_of($dir), qr/design \(|done: design/, 'nor with a new branch of an old name');
};

subtest 'another version of Superpowers' => sub {
	my $dir = repo();
	installed($StageLink::Stages::TESTED);
	is_deeply(hook('start', $dir, hook_event_name => 'SessionStart', source => 'resume'), {}, 'the tested one is no news');
	installed('99.1.0');
	my $answer = hook('start', $dir, hook_event_name => 'SessionStart', source => 'resume');
	like($answer->{systemMessage}, qr/tested with Superpowers \Q$StageLink::Stages::TESTED\E, and 99\.1\.0 is installed/, 'the user is told');
	is($answer->{additionalContext}, undef, 'and Claude is not');
	is_deeply(hook('start', $dir, hook_event_name => 'SessionStart', source => 'resume'), {}, 'once');
	unlink $installed;
};

done_testing();
