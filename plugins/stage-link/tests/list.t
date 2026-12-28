use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use JSON::PP ();
use Sandbox;

my @list = @StageLink::Stages::LIST;

subtest 'the list is whole' => sub {
	my %id;
	for my $stage (@list) {
		ok(!$id{ $stage->{id} }++, "$stage->{id} is there once");
		ok(length($stage->{$_} // ''), "$stage->{id} has $_") for qw(plugin why proof);
		like($stage->{needed}, qr/^(?:always|large|marked|milestone)\z/, "$stage->{id} says when it is needed");
		is(StageLink::Stages::of_skill($_), $stage, "$_ leads to it") for StageLink::Stages::skills($stage);
		for my $line (map { ref $_ ? $_->[1] : () } @{ $stage->{says} }) {
			ok((grep { $_ eq $line } StageLink::Stages::plugins()), "$stage->{id} depends on a plugin of the list: $line");
		}
	}
};

subtest 'what is made from it' => sub {
	my $readme = read_file("$PLUGIN/README.md");
	ok(index($readme, StageLink::Stages::table()) >= 0, 'the table in the README') or diag(StageLink::Stages::table());
	like($readme, qr/\Q$StageLink::Stages::TESTED\E/, 'the tested version in the README');
	like($readme, qr/$StageLink::Stages::SMALL{lines} changed lines in up to $StageLink::Stages::SMALL{files} files/, 'the size of a small change in the README');
	my $hooks = JSON::PP->new->decode(read_file("$PLUGIN/hooks/hooks.json"))->{hooks};
	my $typed = $hooks->{UserPromptExpansion}[0]{matcher};
	like($_, qr/\A(?:$typed)\z/, "$_ is seen when the user types it") for map { StageLink::Stages::skills($_) } @list;
	unlike($_, qr/\A(?:$typed)\z/, "$_ is not") for qw(tdd:write-tests review);
};

subtest 'our words only' => sub {
	# The marketplace holds our plugins: none of them may need this one.
	for my $other (qw(change-review agent-retro evidence-tests spec-sync)) {
		next if !-d "$PLUGIN/../$other";
		my @files = glob "'$PLUGIN/../$other/scripts/*.pl' '$PLUGIN/../$other/scripts/*/*.pm' '$PLUGIN/../$other/skills/*/SKILL.md' '$PLUGIN/../$other/agents/*.md'";
		ok(!(grep { (read_file($_) // '') =~ /superpowers|stage-link/i } @files), "$other knows nothing of this plugin or of Superpowers");
	}
};

subtest 'the names of change-review' => sub {
	my $other = "$PLUGIN/../change-review";
	plan(skip_all => 'change-review is not beside this plugin') if !-d $other;
	my ($build) = grep { $_->{id} eq 'build' } @list;
	my ($text) = grep { /change-review:task-reviewer/ } StageLink::Stages::lines($build, { 'change-review' => 1 });
	ok($text, 'the build names the reviewer of single tasks') or return;
	my $agent = read_file("$other/agents/task-reviewer.md");
	ok(defined $agent, 'change-review has this agent') or return;
	my @input = $text =~ /`(\w+:[^`]*)`/g;
	for my $line (qw(Folder Task Report Diff Commits Constraints Findings)) {
		ok((grep { /^$line:/ } @input), "the text names the line $line");
	}
	ok(index($agent, "`$_`") >= 0, "the agent knows the line $_") for @input;
};

subtest 'the names of Superpowers' => sub {
	my $dir = $ENV{SUPERPOWERS_DIR} or plan(skip_all => 'SUPERPOWERS_DIR is not set');
	like(read_file("$dir/.claude-plugin/plugin.json"), qr/"version": "\Q$StageLink::Stages::TESTED\E"/, 'it is the tested version');
	for my $stage (grep { $_->{plugin} eq $StageLink::Stages::BASE } @list) {
		ok(-e "$dir/skills/$_/SKILL.md", "it has the skill $_") for @{ $stage->{skills} };
	}
	like(read_file("$dir/skills/writing-plans/SKILL.md"), qr/^> .*(?:$StageLink::Stages::PLAN)/m, 'a plan names the skill that builds it');
	like(read_file("$dir/skills/writing-plans/SKILL.md"), qr/^\*\*Spec:\*\*.*^### Task N/ms, 'and its spec, and numbers its tasks');
	like(read_file("$dir/skills/requesting-code-review/code-reviewer.md"), $StageLink::Stages::REVIEWER, 'the final reviewer is known by its words');
	unlike(read_file("$dir/skills/subagent-driven-development/$_"), $StageLink::Stages::REVIEWER, "$_ is not taken for it") for qw(task-reviewer-prompt.md implementer-prompt.md re-review-prompt.md);
	like(read_file("$dir/skills/subagent-driven-development/task-reviewer-prompt.md"), qr/\Q$_\E/, "the reviewer of a task speaks of $_") for 'Critical', 'Important', 'Minor', 'Spec Compliance', 'Task quality';
	like(read_file("$dir/skills/subagent-driven-development/scripts/sdd-workspace"), qr{\.superpowers/sdd}, 'the ledger is where it is looked for');
	like(read_file("$dir/skills/executing-plans/SKILL.md"), qr/`Task <N>: complete/, 'and says which tasks are complete');
};

done_testing();
