#!/usr/bin/env perl

# Keeps what a proof has shown, so that people and other tools can see it.
#
#   proof.pl --data DIR begin [uncommitted | branch | A..B | audit] < ASKED
#   proof.pl --data DIR rules ID < RULES
#   proof.pl --data DIR result ID [--open "NUMBER: REASON"]...
#
# ASKED holds the tasks or rules that were asked for, one in a line, or nothing.
# They get the numbers P1, P2, P3, with a letter because plans have numbers too.
# RULES adds the rules that were found, each with its own number: "P2.1 ..."
# belongs to what was asked as P2, "P4 ..." stands alone. What is on the list
# stays on it. mutate.pl --proof ID adds verdicts.
#
# A rule is proven when a mutant of it was KILLED and the mutated file is still
# the same, and no other mutant of it only SURVIVED. Of each command the last
# verdict on a mutant counts. A rule with rules below it and no mutant of its own
# is only their heading. A proof has passed when at least one rule is proven and
# every other one was left open by name.
#
# The result is a line in evidence-tests/results.tsv in the git directory that
# all worktrees share: time, status (passed or failed), base, head, tree, branch
# and words. Base and head are commits, tree is the files as they are now, the
# uncommitted ones included. The last line for the same head and tree counts.
# It never covers more than the tests have seen: nothing is recorded on another
# branch, for an audit or a range at another commit, or as passed when a file has
# changed since the last mutation run.

use strict;
use warnings;
my $umask;
BEGIN { $umask = umask }
use Digest::MD5 qw(md5_hex);
use File::Basename qw(dirname);
use File::Path ();
use File::Spec ();
use File::Temp ();
use Getopt::Long ();

require(File::Spec->rel2abs(dirname(__FILE__)) . '/mutate.pl');
# The results are not private to this plugin.
umask $umask;

my @USUAL = ('main', 'master', 'trunk');

my %opt = (open => []);
binmode $_ for \*STDIN, \*STDOUT;
Getopt::Long::Configure('no_auto_abbrev', 'no_ignore_case');
Getopt::Long::GetOptions(\%opt, 'data=s', 'open=s@') or usage();
my ($what, $which, $more) = @ARGV;
usage() if !length($opt{data} // '') || !defined $what || defined $more;
my $data = data($opt{data});
exit($what eq 'begin' ? begin($which // '') : !defined $which ? usage() : $what eq 'rules' ? add_rules($which) : $what eq 'result' ? result($which) : usage());

sub usage { die "Usage: proof.pl --data DIR begin [uncommitted | branch | A..B | audit] | rules ID | result ID [--open \"NUMBER: REASON\"]...\n" }

sub begin {
	my ($target) = @_;
	my @asked = map { s/^\s*(?:[-*]\s+)?//r =~ s/\s+/ /gr =~ s/ \z//r } grep { /\S/ } split /\n/, do { local $/; <STDIN> } // '';
	my ($top, $common) = git('.', 'rev-parse', '--path-format=absolute', '--show-toplevel', '--git-common-dir');
	my $head = defined $top ? commit($top, 'HEAD') : undef;
	if (!defined $head) {
		print "There is no git repository with a commit here, so the result cannot be kept. Work without a proof number.\n";
		return 0;
	}
	my $base = base($top, $head, $target, scalar @asked);
	my $all = "$data/proofs";
	File::Path::make_path($all);
	if (opendir my $list, $all) {
		File::Path::remove_tree($_) for grep { -M $_ > 30 } map { "$all/$_" } grep { /^\w+\z/ } readdir $list;
	}
	my $folder = File::Temp::tempdir('XXXXXXXXXX', DIR => $all);
	my ($id) = $folder =~ /(\w+)\z/;
	my $number = 0;
	keep("$folder/rules", join '', map { 'P' . ++$number . "\t$_\n" } @asked);
	keep("$folder/state", fields(top => real($top), common => $common, base => $base, head => $head, fixed => $target eq 'audit' || $target =~ /\.\./ ? $target : '', branch => scalar(git($top, 'symbolic-ref', '--quiet', '--short', 'HEAD')) // ''));
	my $commits = git($top, 'rev-list', '--count', "$base..$head");
	print "Proof: $id\n";
	print $target eq 'audit' ? "An audit covers no change: its result is kept beside the present commit.\n"
		: "It covers " . ($commits ? "$commits commit(s) since " . substr($base, 0, 10) . ' and ' : '') . "the uncommitted changes in $top\n";
	print map { "$_->[0] $_->[1]\n" } rules($id);
	return 0;
}

# The commit from which on the change is taken as covered.
sub base {
	my ($top, $head, $target, $asked) = @_;
	return $head if $target eq 'uncommitted' || $target eq 'audit';
	if ($target =~ /^(.+?)\.\.(\.?)(.*)\z/) {
		my ($from, $to) = (commit($top, $1), commit($top, $3 eq '' ? 'HEAD' : $3));
		die "Cannot find both ends of $target.\n" if !$from || !$to;
		die "$3 is not the commit that is checked out here, and the tests run on that one. Check it out first, in a worktree if you like.\n" if $to ne $head;
		return $2 ? scalar git($top, 'merge-base', $from, $to) : $from;
	}
	die "\"$target\" is none of: uncommitted, branch, A..B, audit.\n" if $target !~ /^(?:branch)?\z/;
	return $head if $target eq '' && !$asked && length(git($top, 'status', '--porcelain') // '');

	# Where the branch left the default branch, here or on the remote: the nearer
	# of the two is the true one.
	my %ref = map { /^(\S+) ?(\S*)/ ? ($1 => $2) : () } git($top, 'for-each-ref', '--format=%(refname) %(symref)',
		'refs/remotes/origin/HEAD', map { ("refs/heads/$_", "refs/remotes/origin/$_") } @USUAL);
	my ($default) = ($ref{'refs/remotes/origin/HEAD'} // '') =~ m{^refs/remotes/origin/(.+)};
	($default) = grep { exists $ref{"refs/heads/$_"} || exists $ref{"refs/remotes/origin/$_"} } @USUAL if !defined $default;
	my ($best, $distance);
	for my $ref (defined $default ? ("refs/heads/$default", "refs/remotes/origin/$default") : ()) {
		my $from = git($top, 'merge-base', $head, $ref) or next;
		my $count = git($top, 'rev-list', '--count', "$from..$head");
		($best, $distance) = ($from, $count) if $count && (!defined $distance || $count < $distance);
	}
	return $best // $head;
}

sub add_rules {
	my ($id) = @_;
	my $folder = proof_folder($id);
	my $lock = locked("$folder/lock", 5) // die "The list is in use.\n";
	my %is = map { @$_ } rules($id);
	my @new;
	for my $line (grep { /\S/ } split /\n/, do { local $/; <STDIN> } // '') {
		my ($number, $text) = $line =~ /^\s*(P\d+(?:\.\d+)*)[.):]?\s+(.*\S)/ or die "Nothing was added: this line does not begin with a number like P2.1: $line\n";
		$text =~ s/\s+/ /g;
		die "Nothing was added: $number is on the list already, as \"$is{$number}\".\n" if ($is{$number} // $text) ne $text;
		die "Nothing was added: there is no $1 to which $number could belong.\n" if $number =~ /^(.*)\.\d+\z/ && !exists $is{$1};
		push @new, "$number\t$text\n" if !exists $is{$number};
		$is{$number} = $text;
	}
	add("$folder/rules", join '', @new);
	print "The list:\n", map { "$_->[0] $_->[1]\n" } rules($id);
	return 0;
}

# The state of every rule: [number, text, whether it is proven, words], without
# the last two for a heading. Before them the files that the last run has seen.
sub judged {
	my ($id, $top) = @_;
	my (%by, %void, %now);
	my $seen = '';
	for (split /\n/, read_file(proof_folder($id) . '/verdicts') // '') {
		my (undef, $rule, $verdict, $file, $content, $change, $name, $tree, $command) = split /\t/;
		# A test that has failed has run.
		$seen = $tree if $verdict eq 'KILLED';
		$now{$file} //= md5_hex(read_file("$top/$file") // '');
		if ($now{$file} ne $content) { $void{$rule}{$file} = 1; next }
		my $mutant = $by{$rule}{"$file $change"} //= { name => $name };
		$mutant->{by}{$command} = $verdict;
	}
	my @rules = map { $_->[1] } sort { $a->[0] cmp $b->[0] } map { [join('', map { sprintf '%09d', $_ } $_->[0] =~ /\d+/g), $_] } rules($id);
	my @judged;
	for (@rules) {
		my ($number, $text) = @$_;
		my @mutants = values %{ $by{$number} || {} };
		my $says = sub { my ($mutant, $verdict) = @_; return scalar grep { $_ eq $verdict } values %{ $mutant->{by} } };
		my $killed = grep { $says->($_, 'KILLED') } @mutants;
		# Killed by one test file and not noticed by another is killed.
		my @alive = sort map { $_->{name} } grep { $says->($_, 'SURVIVED') && !$says->($_, 'KILLED') } @mutants;
		if (!@mutants && !$void{$number} && grep { index($_->[0], "$number.") == 0 } @rules) { push @judged, [$number, $text]; next }
		push @judged, [$number, $text, $killed && !@alive,
			@alive ? 'survived: ' . join('; ', @alive)
				: $killed ? "$killed mutant(s) killed"
				: $void{$number} ? 'nothing that counts: ' . join(', ', sort keys %{ $void{$number} }) . ' has changed since'
				: 'no mutant was killed'];
	}
	return ($seen, @judged);
}

# What stands in the way of a result, or ''.
sub in_the_way {
	my ($state) = @_;
	for (jobs()) {
		my ($run) = grep { %$_ } record_of($_, 'record'), record_of($_, 'run');
		return 'a mutation run on ' . native($run->{path} // '?') . ' is at work or has left its mutant there. Run mutate.pl --recover first'
			if $run && folded($run->{project} // '') eq folded($state->{top});
	}
	my $why = moved($state, $state->{top});
	return $why && "the proof began $why. Begin a new one for what is here now";
}

sub not_recorded { print "Not recorded: $_[0].\n"; return 3 }

sub result {
	my ($id) = @_;
	my $state = record_of(proof_folder($id), 'state');
	my $top = $state->{top};
	my $why = in_the_way($state);
	return not_recorded($why) if $why;
	my $head = commit($top, 'HEAD') // die "Not recorded: git cannot read the present commit.\n";
	my $tree = tree($top) // die "Not recorded: git cannot read the present files.\n";
	my ($seen, @rules) = judged($id, $top);
	my %open;
	for (@{ $opt{open} }) {
		my ($number, $reason) = /^\s*(P\d+(?:\.\d+)*)\s*:\s*(.*\S)/s or die "--open needs a number and a reason, like \"P2.1: the reason\", not \"$_\".\n";
		die "There is no rule $number to leave open.\n" if !grep { $_->[0] eq $number && defined $_->[3] } @rules;
		$open{$number} = $reason =~ s/\s+/ /gr;
	}
	my @single = grep { defined $_->[3] } @rules;
	my $proven = grep { $_->[2] } @single;
	my @open = grep { !$_->[2] } @single;
	my $passed = $proven && !grep { !defined $open{ $_->[0] } } @open;
	for (@rules) {
		my ($number, $text, $well, $words) = @$_;
		print("$number $text\n"), next if !defined $words;
		print "$number $text: ", ($well ? 'PROVEN' : 'OPEN'), ", $words", (!$well && defined $open{$number} ? ". Left open: $open{$number}" : ''), "\n";
	}
	print "There is no rule on the list.\n" if !@rules;

	if ($passed && $seen ne $tree) {
		my @files = git($top, 'diff', '--name-only', '--no-renames', $seen, $tree);
		my $more = @files > 5 ? ' and ' . (@files - 5) . ' more' : '';
		splice @files, 5 if @files > 5;
		return not_recorded('changed since the last mutation run of this proof: ' . join(', ', @files) . "$more. Run a mutant again, so that the tests run with it");
	}
	# What was judged is what is named, and no mutant is in it.
	# The files first: a run that starts after that does not matter any more.
	my $same = (tree($top) // '') eq $tree && (commit($top, 'HEAD') // '') eq $head;
	$why = in_the_way($state) || !$same && 'files have changed meanwhile. Try again';
	return not_recorded($why) if $why;
	# An audit covers no change: a commit of files that are not committed yet is one.
	my $files = $state->{fixed} eq 'audit' && $tree ne git($top, 'rev-parse', 'HEAD^{tree}') ? '' : $tree;
	my $words = "$proven proven" . join '', map { "; open $_->[0] $_->[1]" . (defined $open{ $_->[0] } ? " ($open{$_->[0]})" : '') } @open;
	$words =~ s/[\t\r\n]+/ /g;
	my $status = $passed ? 'passed' : 'failed';
	my $file = "$state->{common}/evidence-tests/results.tsv";
	File::Path::make_path(dirname($file));
	add($file, join("\t", int time, $status, $state->{base}, $head, $files, $state->{branch}, $words) . "\n");
	print "Recorded as $status: $proven of " . @single . ' proven'
		. (@open ? ', ' . (grep { defined $open{ $_->[0] } } @open) . ' left open by name, ' . (grep { !defined $open{ $_->[0] } } @open) . ' open' : '')
		. '. It counts for commit ' . substr($head, 0, 10) . (length $files ? " and for a commit of exactly the present files.\n" : ", not for the uncommitted changes.\n");
	return $passed ? 0 : 1;
}
