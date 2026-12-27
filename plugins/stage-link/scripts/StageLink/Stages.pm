package StageLink::Stages;

# The process, in one place. The texts of the hooks, the question before a
# merge, the table in the README and the tests are made from this list. To
# replace a tool or a stage, change its entry here.
#
#   id, name    how the stage is called
#   plugin      who does it, and skills: how to call it (the first is the usual one)
#   needed      always | large (not for a small change) | marked (only for tasks
#               that the plan marks) | milestone (not part of a single branch)
#   ends        yes: it ends with the user's yes, not by itself
#   why, proof  for people: when it is needed, and what shows that it was done
#   record      the results that the plugin keeps in the common git directory, and
#               whether "every" commit needs a passed one or the last one is enough (any)
#   says        what Claude is told when the stage begins. A line may depend on
#               a plugin: [with => PLUGIN, TEXT] or [without => PLUGIN, TEXT].
#               {default} is the default branch, {small} the size of a small
#               change, {ask} the command that asks the user to leave a stage
#               out, {state} where the branch stands.
#   agent       what an agent is told that does this stage for another session

use strict;
use warnings;

our $BASE = 'superpowers';
our $TESTED = '7.1.0';
our $MARKET = 'diableroua-agent-toolkit';

# A change up to this size goes without the stages marked "large".
our %SMALL = (lines => 60, files => 3);

# Files that say nothing about the size of a change: tests and lock files.
our $ASIDE = qr{(?:^|/)(?:tests?|__tests__|testdata|fixtures|spec)/(?!.*\.md\z)|[._-](?:test|spec)s?\.\w+\z|(?:^|/)test_[^/]+\z|\.t\z|(?:^|/)(?:package-lock\.json|npm-shrinkwrap\.json|pnpm-lock\.yaml|go\.sum|[^/]*\.lock)\z}i;

# Work whose tests must be shown to fail. The plan marks such tasks with $MARK.
our $RISK = 'stored data, money, calculations others rely on, security, access rights, migrations or concurrency';
our $MARK = '**Proof:** evidence-tests';

# How a plan of $BASE is known: it names the skill that builds it and has tasks.
our $PLAN = 'superpowers:(executing-plans|subagent-driven-development)';

# The reviewer of $BASE that the stage "review" replaces: words of its prompt.
our $REVIEWER = qr/Senior Code Reviewer/;

# Plugins that bring a second process for the same work.
our @RIVALS = qw(sdd tdd sadd review reflexion);

our @LIST = (
	{
		id => 'design', plugin => 'superpowers', skills => ['brainstorming'], needed => 'large', ends => 'yes',
		why => 'every change that is not small', proof => 'a new design or spec on the branch, or one that the plan names',
		says => [
			'{default} gets no commit without the user\'s yes: a task branch exists before the design document is committed. Commits on it need no question.',
			'Once the design is approved, superpowers:writing-plans begins in the same turn. A small change (up to {small}) that was shown whole and approved needs neither plan nor proof: it is built on its branch and goes to the review, and there is nothing to ask about the other stages.',
			'A larger change goes through every stage. If you doubt that one is needed here, do not drop it silently: {ask} asks the user with your reason and records the answer, so no other question about it is needed. The merge question names it once more.',
		],
	},
	{
		id => 'plan', plugin => 'superpowers', skills => ['writing-plans'], needed => 'large', ends => 'yes',
		why => 'every change that is not small', proof => 'a new plan with tasks on the branch',
		says => [
			'The plan is committed on the task branch.',
			[with => 'evidence-tests', "A task that touches $RISK has the line `$MARK` under its heading. The stage proof goes by these lines."],
			'Parts with no common files, no common state and no order between them can be separate plans built at the same time, which Superpowers does not do by itself: each part in its own worktree and branch, by a background agent that follows superpowers:executing-plans, with its own review, and merged one by one with all tests after each merge. Where the work has such parts, the question about the plan offers this too and says whether it is worth it: every part pays for its own set-up, review and merge, so for small parts it is not.',
			'After the user\'s yes to the plan the build begins in the same turn.',
		],
	},
	{
		id => 'build', plugin => 'superpowers', skills => ['subagent-driven-development', 'executing-plans'], needed => 'large',
		why => 'every change that is not small', proof => 'commits on the branch, and no task left in the ledger while it exists',
		says => [
			[with => 'change-review', "Where the skill has each task reviewed, the agent change-review:task-reviewer does it, unless the project names a reviewer of its own; if there is no such agent here, the skill's own reviewer stays. Its prompt is these lines and not the skill's template, which forbids what this agent does: `Folder:` (where the task was built), `Task:`, `Report:` and `Diff:` (the files), `Commits: BASE..HEAD`, `Constraints:` (word for word from the plan). Its blocker, major and minor are Critical, Important and Minor there. Fixes are checked by a new run of the same agent, with `Findings:` as one more line and the diff and commits of the fixes alone: never by the builder, and never by continuing the earlier reviewer. The model is chosen as the skill says."],
			[with => 'evidence-tests', "After the last task: evidence-tests:prove for the tasks that the plan marks with `$MARK`, if there are any, and a commit of its tests."],
			[with => 'change-review', 'Then the final review. In this project it is change-review:review over the whole branch, {default}...HEAD, in place of the reviewer that the skill names; a hook refuses that one.'],
			'Then superpowers:finishing-a-development-branch. Each of these begins by itself, without a question.',
		],
		agent => 'You build one part for another session. Your work ends with the last task: report the branch, its last commit and your rulings. The final review and the merge belong to the session that started you.',
	},
	{
		id => 'proof', plugin => 'evidence-tests', skills => ['prove'], needed => 'marked',
		why => "tasks that touch $RISK", proof => 'a passed last result on the branch; while evidence-tests keeps none, only that it was started', record => ['evidence-tests/results.tsv', 'any'],
		says => [
			'It is for the tasks marked in the plan. Its tests are committed before the next stage, because they are reviewed too.',
			[with => 'change-review', 'Next: change-review:review over the whole branch, without a question.'],
		],
	},
	{
		id => 'review', plugin => 'change-review', skills => ['review'], needed => 'always',
		why => 'every change', proof => 'a passed review of every commit of the branch', record => ['change-review/reviews.tsv', 'every'],
		says => [
			'On a task branch of this process, what to fix is settled: every blocker and major is fixed now, and the fixes are checked. The rest is listed beside the merge question. So there is no question about it here. This does not hold for the work of others, such as their pull request: there the findings are only reported.',
			'Next: superpowers:finishing-a-development-branch, without a question.',
		],
	},
	{
		id => 'merge', plugin => 'superpowers', skills => ['finishing-a-development-branch'], needed => 'always',
		why => 'every change', proof => 'the branch is part of the default branch',
		says => [
			'{state}',
			'Beside the menu stand the findings of the review that are still open and the rulings made during the build.',
			'Merging, pushing and publishing are separate decisions: a yes to one is no yes to the next.',
			[with => 'spec-sync', 'If this merge closes a stage or a release of the project, offer spec-sync:compare after it.'],
		],
	},
	{
		id => 'settle', plugin => 'spec-sync', skills => ['compare', 'document'], needed => 'milestone',
		why => 'the end of a stage or a release', proof => 'its journal of decisions', says => [],
	},
	{
		id => 'retro', plugin => 'agent-retro', skills => ['retro'], needed => 'milestone',
		why => 'about every ten merges; it suggests itself', proof => 'its kept report', says => [],
	},
);

sub plugins {
	my %seen;
	return grep { !$seen{$_}++ } map { $_->{plugin} } @LIST;
}

sub of_plugin { return map { $_->{id} } grep { $_->{plugin} eq $_[0] } @LIST }

# The stage of a skill. Claude may leave out the name of the plugin.
sub of_skill {
	my ($name) = @_;
	my ($plugin, $skill) = $name =~ /^(?:([^:]+):)?(.+)\z/ or return;
	for my $stage (@LIST) {
		next if !grep { $_ eq $skill } @{ $stage->{skills} };
		return $stage if defined $plugin ? $plugin eq $stage->{plugin} : $stage->{plugin} eq $BASE;
	}
	return;
}

# The lines for a stage, for the plugins that are on (a hash).
sub lines {
	my ($stage, $on) = @_;
	return map { ref $_ ? (($_->[0] eq 'with') == !!$on->{ $_->[1] } ? $_->[2] : ()) : $_ } @{ $stage->{says} };
}

sub small { return "$SMALL{lines} changed lines in up to $SMALL{files} files" }

# The stages of a branch in one line, with $now in capitals.
sub order {
	my ($now) = @_;
	return join ' > ', map {
		($_->{id} eq ($now // '') ? uc $_->{id} : $_->{id}) . ($_->{needed} eq 'marked' ? ' (tasks marked in the plan)' : '')
	} grep { $_->{needed} ne 'milestone' } @LIST;
}

sub table {
	return join '', "| Stage | Skill | Needed for | What shows that it was done |\n| :- | :- | :- | :- |\n",
		map { "| $_->{id} | " . join(' or ', map { "`$_`" } skills($_)) . " | $_->{why} | $_->{proof} |\n" } @LIST;
}

sub skills { my ($stage) = @_; return map { "$stage->{plugin}:$_" } @{ $stage->{skills} } }

1;
