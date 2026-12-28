use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use JSON::PP ();
use Test::More;
use Time::HiRes qw(sleep);
use Sandbox;

# The script that breaks code and puts it back is that of evidence-tests, byte
# for byte, because each plugin is installed alone.

my $root = "$FindBin::Bin/..";
my $other = "$root/../evidence-tests";

sub hooks { return JSON::PP->new->utf8->decode(read_file("$_[0]/hooks/hooks.json"))->{hooks} }

# Each hook that runs the script: its event, matcher, command and time.
sub recovering {
	my ($hooks) = @_;
	my @found;
	for my $event (sort keys %$hooks) {
		for my $group (@{ $hooks->{$event} }) {
			push @found, map { join ' | ', $event, $group->{matcher} // '', $_->{command}, $_->{timeout} }
				grep { $_->{command} =~ /mutate\.pl/ } @{ $group->{hooks} };
		}
	}
	return @found;
}

subtest 'the same script' => sub {
	plan skip_all => 'evidence-tests is not beside this plugin' if !-d $other;
	is(read_file("$SCRIPTS/mutate.pl"), read_file("$other/scripts/mutate.pl"), 'byte for byte');
};

subtest 'the same hooks' => sub {
	plan skip_all => 'evidence-tests is not beside this plugin' if !-d $other;
	my %own = map { $_ => 1 } recovering(hooks($root));
	my @wanted = recovering(hooks($other));
	ok(@wanted, 'evidence-tests has some');
	ok($own{$_}, $_) for @wanted;
};

sub wait_for {
	my ($true) = @_;
	for (1 .. 300) { return 1 if $true->(); sleep 0.05 }
	return 0;
}

subtest 'a run whose agent has ended' => sub {
	my $dir = repo();
	my $data = "$dir/../data";
	my $price = read_file("$dir/price.js");
	# The test hangs on the mutant, and says which process to end afterwards.
	write_file("$dir/wait.pl", <<'PERL');
open my $in, '<', 'price.js' or die;
exit 0 if <$in> =~ /= 1;/;
open my $out, '>', '../hangs' or die;
print {$out} $$;
close $out;
sleep 30;
PERL
	write_file("$dir/../input", "<<<<<<< a wrong price\n= 1;\n=======\n= 2;\n>>>>>>>\n");
	local $ENV{CLAUDE_CODE_SESSION_ID} = 'one';
	my $pid = fork // die;
	if (!$pid) {
		chdir $dir;
		open STDIN, '<', '../input';
		open STDOUT, '>', '../said';
		open STDERR, '>&', \*STDOUT;
		exec $^X, "$SCRIPTS/mutate.pl", '--data', $data, '--file', 'price.js', '--', $^X, 'wait.pl';
	}
	my $hangs = ok(wait_for(sub { -s "$dir/../hangs" }), 'the test hangs on the mutant');
	kill 'KILL', $pid;
	waitpid $pid, 0;
	if (!$hangs) {
		diag(read_file("$dir/../said") // 'it said nothing');
		return;
	}
	kill 'KILL', read_file("$dir/../hangs");
	like(read_file("$dir/price.js"), qr/= 2;/, 'the mutant stays in the file');

	my ($command) = map { $_->{command} } map { @{ $_->{hooks} } } @{ hooks($root)->{SubagentStop} // [] };
	ok($command, 'there is a hook for the end of an agent') or return;
	$command =~ s/\$\{CLAUDE_PLUGIN_ROOT\}/$root/;
	$command =~ s/\$\{CLAUDE_PLUGIN_DATA\}/$data/;
	like(`echo '{}' | $command 2>&1`, qr/Restored/, 'it tells of it');
	is(read_file("$dir/price.js"), $price, 'and the file is as it was');
};

# The session stays in the main folder, and its agent works in a linked worktree.
subtest 'an agent that works in another worktree' => sub {
	my $main = repo();
	my $tree = "$main/../tree";
	git($main, 'worktree', 'add', '-q', $tree, '-b', 'task');
	my $data = "$main/../data";
	my $price = read_file("$tree/price.js");
	write_file("$tree/wait.pl", <<'PERL');
open my $in, '<', 'price.js' or die;
exit 0 if <$in> =~ /= 1;/;
open my $out, '>', '../hangs' or die;
print {$out} $$;
close $out;
sleep 60;
PERL
	write_file("$tree/../input", "<<<<<<< a wrong price\n= 1;\n=======\n= 2;\n>>>>>>>\n");
	local $ENV{CLAUDE_CODE_SESSION_ID} = 'one';
	my $pid = fork // die;
	if (!$pid) {
		chdir $tree;
		open STDIN, '<', '../input';
		open STDOUT, '>', '../said';
		open STDERR, '>&', \*STDOUT;
		exec $^X, "$SCRIPTS/mutate.pl", '--data', $data, '--file', 'price.js', '--', $^X, 'wait.pl';
	}
	if (!ok(wait_for(sub { -s "$tree/../hangs" }), 'the test hangs on the mutant')) {
		kill 'KILL', $pid;
		diag(read_file("$tree/../said") // 'it said nothing');
		return;
	}

	my ($command) = map { $_->{command} } map { @{ $_->{hooks} } } @{ hooks($root)->{SubagentStop} // [] };
	$command =~ s/\$\{CLAUDE_PLUGIN_ROOT\}/$root/;
	$command =~ s/\$\{CLAUDE_PLUGIN_DATA\}/$data/;
	# The end of an agent whose history names the given folder.
	my $ends = sub {
		my ($folder) = @_;
		my $json = JSON::PP->new->utf8->canonical;
		write_file("$main/../history.jsonl", $json->encode({ input => { command => "cd \"$folder\" && perl mutate.pl --file price.js" } }) . "\n");
		write_file("$main/../call", $json->encode({ agent_transcript_path => "$main/../history.jsonl", cwd => $main }));
		return `cd '$main' && $command <../call 2>&1`;
	};
	# Git names a worktree as Claude Code writes paths.
	my ($linked) = git($main, 'worktree', 'list', '--porcelain') =~ m{^worktree (.*/tree)$}m;
	is($ends->("$linked-2"), '', 'an agent that names another folder says nothing');
	like(read_file("$tree/price.js"), qr/= 2;/, 'and the run goes on');
	like($ends->($linked), qr/Stopped the mutation run on .*price\.js/, 'the end of the agent that names the worktree ends it');
	is(read_file("$tree/price.js"), $price, 'and the file is back');
	waitpid $pid, 0;
	is($? >> 8, 130, 'the run has ended itself');
	kill 'KILL', read_file("$tree/../hangs");
};

done_testing;
