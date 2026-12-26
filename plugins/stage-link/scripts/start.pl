#!/usr/bin/env perl

# SessionStart hook. In a project that has not decided yet: one line that tells
# Claude to ask, once, "by the process or without it". In a project by the
# process: where the branch stands, also after a compaction. Silent outside git
# repositories, for agents and in projects without the process. Its own errors
# stop nothing.

use strict;
use warnings;
no warnings 'once';
BEGIN { unshift @INC, $0 =~ m{(.*)[/\\]} ? $1 : '.' }
use StageLink::Settings ();

local $SIG{__WARN__} = sub { };
exit 0 if ($ENV{STAGE_LINK} // '') eq 'off';
eval { main(); 1 };
exit 0;

sub main {
	require JSON::PP;
	require StageLink::Branch;
	require StageLink::Text;
	my $call = JSON::PP->new->utf8->decode(do { local $/; <STDIN> });
	return if $call->{agent_id};
	my $dir = StageLink::Settings::dir();
	my $settings = StageLink::Settings::look($dir);
	# What is in force here, and what the project has answered. Superpowers can be
	# on for the user everywhere: that is no answer for this project.
	my $on = $settings->{on}{$StageLink::Stages::BASE} ? 1 : 0;
	my $by = $settings->{answer};
	return if defined $by && !$by;
	my $repo = StageLink::Branch::open_repo($dir) or return;

	# The answer can stand in a folder whose settings do not reach this one.
	for my $folder ($repo->{top}, $repo->{main} // ()) {
		last if defined $by;
		next if same($folder, $dir);
		my $answer = StageLink::Settings::look($folder)->{answer} // next;
		$by = $answer;
		last if $answer == $on;
		return if StageLink::Settings::alone();
		return StageLink::Text::say($call, "stage-link: the answer for this project is given in $folder: "
			. ($answer ? 'by the process of Superpowers' : 'without the process') . ". It does not reach $dir, because Claude Code reads project settings only from the folder where it starts. Tell the user in one sentence. "
			. ($repo->{worktree} ? StageLink::Text::command($answer ? 'by' : 'without', $settings, 'local') . ' in this folder carries it over, from the next session on.' : "Starting Claude Code in $folder settles it."));
	}
	# A question that nobody can answer would only take the place of the work.
	return StageLink::Settings::alone() ? () : StageLink::Text::say($call, question($repo, $settings)) if !defined $by;
	return if !$by;

	# A resumed session still has the text of its start.
	my @said = (($call->{source} // '') =~ /^(?:resume|fork)\z/ ? () : rule($repo), standing($repo, $settings, $call));
	my $base = $StageLink::Stages::BASE;
	if (!StageLink::Settings::alone() && StageLink::Text::absent($base, $repo, $settings, $dir)) {
		unshift @said, "stage-link: this project is developed by the process of Superpowers, but Superpowers is not installed for it on this computer, so its skills are missing. Tell the user now and offer to install it, after a yes: `claude plugin install $settings->{id}{$base} --scope $settings->{scope}`. It is there from the next session on.";
	}
	my $version = (StageLink::Settings::installed($settings->{id}{$base}, $dir, @$repo{qw(top main)}) // {})->{version};
	my $told = "$StageLink::Stages::BASE $version" if defined $version && $version ne $StageLink::Stages::TESTED;
	my $warning;
	if ($told && !grep { $_->{what} eq 'told' && $_->{text} eq $told } StageLink::Branch::notes($repo)) {
		$warning = "stage-link was tested with Superpowers $StageLink::Stages::TESTED, and $version is installed. If its skills have other names now, the stages are not linked any more; the question before a merge stays.";
		StageLink::Branch::note($repo, $call->{session_id}, '', '-', 'told', $told);
	}
	StageLink::Text::say($call, join("\n", @said), $warning) if @said || $warning;
}

sub same { return lc StageLink::Branch::slashes($_[0]) eq lc StageLink::Branch::slashes($_[1]) }

sub question {
	my ($repo, $settings) = @_;
	# Anybody else in the history: also the one author of a project that was cloned.
	my %authors = map { lc($_) => 1 } StageLink::Branch::git($repo->{dir}, 'log', '-n', 300, '--format=%ae');
	delete $authors{ lc(StageLink::Branch::git($repo->{dir}, 'config', 'user.email') // '') };
	my $shared = %authors ? 1 : 0;
	my $id = (StageLink::Settings::installed($StageLink::Stages::BASE, StageLink::Settings::dir(), @$repo{qw(top main)}) // {})->{id};
	$settings->{id}{$StageLink::Stages::BASE} = $id if $id;
	# In the home folder the file of the project would be that of the user.
	my $scope = $shared || StageLink::Settings::of_user(StageLink::Settings::dir()) ? 'local' : 'project';
	return 'stage-link: nobody has decided yet whether this project is developed by the process of Superpowers (design, plan, build with tests first, independent review, merge) or without it. '
		. 'Only the user decides this, once. When a request adds or changes behaviour, a small addition too, the first step is this one question, before files are changed, and the work begins after the answer. '
		. 'Without the question, and without a word about it, go only: an answer about the code, a look around, a fix of a line or two such as a typo. '
		. ($id ? '' : 'Superpowers is not installed for this project yet; "by the process" installs it for this project only, and the user is told so in the question. ')
		. 'By the process: ' . StageLink::Text::command('by', $settings, $scope, !$id) . ', then the user starts a new session. '
		. 'Without: ' . StageLink::Text::command('without', $settings, $scope) . '; then the work goes on as usual. '
		. ($shared ? 'Others have worked on this repository too, so the answer is kept for this user alone (local). With --scope project it would hold for everybody: only if the user says so.'
			: '--scope local instead keeps the answer out of the repository.');
}

# What holds in every session, as a request need not lead to a skill of its own.
sub rule {
	my ($repo) = @_;
	return 'stage-link: this project is developed by a process: ' . StageLink::Stages::order() . '. '
		. 'A fix of a line or two is just made. Everything larger goes through it on a task branch, documents and guides too, and begins with superpowers:brainstorming; '
		. 'a small change (up to ' . StageLink::Stages::small() . ") needs only the review and the merge question. When a stage ends, the next one begins by itself. $repo->{default} gets no commit without the user's yes. "
		. 'A stage is left out only with the user\'s yes: ' . StageLink::Text::ask() . ' asks for it with your reason.';
}

# Where this branch stands, or on the default branch which others are at work.
sub standing {
	my ($repo, $settings, $call) = @_;
	my @notes = StageLink::Branch::notes($repo) or return;
	my ($branch, $default) = @$repo{qw(branch default)};
	my $tip = StageLink::Branch::git($repo->{dir}, 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}') // return;
	my @said;
	if ($branch ne $default) {
		my $look = StageLink::Branch::look($repo, $branch, $tip, $default);
		return if !$look->{commits} && (!%{ $look->{begun} } || $look->{done}{merge});
		@said = StageLink::Branch::describe($repo, $branch, $look, $settings->{on});
		my $next = StageLink::Branch::next_stage($look, $settings->{on});
		push @said, ($look->{begun}{ $next->{id} } ? 'To go on with: ' : 'Next: ') . (StageLink::Stages::skills($next))[0] . '.' if $next;
	}
	else {
		my %last;
		$last{ $_->{branch} } = $_->{stage} for grep { $_->{what} eq 'begun' } @notes;
		my @open = map { my ($name, $where) = split /\t/; $last{$name} ? "$name (last stage begun: $last{$name}" . ($where ? ", in $where" : '') . ')' : () }
			StageLink::Branch::git($repo->{dir}, 'for-each-ref', "--no-merged=$default", '--format=%(refname:short)%09%(worktreepath)', 'refs/heads');
		push @said, 'Branches at work: ' . join(', ', @open[0 .. ($#open > 4 ? 4 : $#open)]) . '.' if @open;
		my ($last) = grep { $_->{what} eq 'begun' && $_->{session} eq ($call->{session_id} // '') } reverse @notes;
		push @said, "The last stage begun in this session: $last->{stage}." if $last && $last->{branch} eq $default;
	}
	return @said;
}
