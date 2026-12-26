#!/usr/bin/env perl

# PreToolUse hook for Bash, PowerShell and Agent, in projects by the process:
# - before a merge or push into the default branch it asks, naming the stages
#   that are missing;
# - "stage.pl leave-out" becomes a question to the user, so that no stage is
#   left out without a yes;
# - the final reviewer of Superpowers is refused where change-review does it;
# - the ledger of Superpowers is copied before a command that may delete it.
# Silent in every other case. Its own errors stop nothing.
#
# The argument is the program that the command starts, as hooks.json filters by
# it: a command with several of them runs this once for each, for its own part.

use strict;
use warnings;
no warnings 'once';
use FindBin ();
use lib $FindBin::Bin;

local $SIG{__WARN__} = sub { };
my $part = shift @ARGV // '';
my $input = do { local $/; <STDIN> } // '';
# A cheap look first: most commands have nothing to do with this.
my %looks = (git => qr/merge|push|worktree|clean/, gh => qr/merge/, perl => qr/stage\.pl/, rm => qr/./, agent => $input =~ /Senior/ ? qr/./ : qr/(?!)/);
exit 0 if $input !~ ($looks{$part} // exit 0);
eval { main(); 1 };
exit 0;

my ($call, $settings);

sub main {
	require JSON::PP;
	require StageLink::Branch;
	require StageLink::Settings;
	require StageLink::Text;
	$call = JSON::PP->new->utf8->decode($input);
	$settings = StageLink::Settings::on(StageLink::Text::project_dir($call)) or return;
	return reviewer() if $part eq 'agent';
	my $command = $call->{tool_input}{command} // return;
	utf8::encode($command);
	my $cwd = $call->{cwd} // '.';
	utf8::encode($cwd);
	return own_script($command, $cwd) if $part eq 'perl';
	return save_ledgers($cwd) if $part eq 'rm';
	save_ledgers($cwd) if $command =~ /\b(?:remove|clean)\b/;
	merges($command, StageLink::Branch::slashes($cwd)) if $command =~ /\b(?:merge|push)\b/;
}

sub decide {
	my ($decision, $reason, $warning) = @_;
	StageLink::Text::say($call, '', $warning, permissionDecision => $decision, permissionDecisionReason => $reason);
}

sub reviewer {
	return if !$settings->{on}{'change-review'} || ($call->{tool_input}{prompt} // '') !~ $StageLink::Stages::REVIEWER;
	decide('deny', 'stage-link: in this project the final review is change-review:review over the whole branch. It takes the place of this reviewer. Start that skill instead.');
}

sub own_script {
	my ($command, $cwd) = @_;
	my $script = quotemeta StageLink::Text::script();
	my ($do) = StageLink::Branch::slashes($command) =~ /\A\s*$script\s+(.*?)\s*\z/s;
	if ($command =~ /leave-out\s+(\S+)\s*(.*)/s) {
		my ($stage, $reason) = ($1, substr $2, 0, 500);
		$reason =~ s/^["']|["']\s*\z//g;
		# No question about a stage that this branch does not need anyway.
		my $repo = StageLink::Branch::open_repo($cwd);
		my $tip = $repo && StageLink::Branch::git($cwd, 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}');
		my $look = $tip && StageLink::Branch::look($repo, $repo->{branch}, $tip, $repo->{default});
		return decide('deny', "stage-link: there is nothing to leave out. $stage is done or not needed for this branch, so go on without it.")
			if $look && $look->{commits} && !grep { $_->[0]{id} eq $stage } StageLink::Branch::open_stages($look, $settings->{on});
		return decide('ask', "stage-link: leave out the stage $stage? The reason given: $reason");
	}
	decide('allow', 'stage-link: its own record') if defined $do && $do =~ /\A(?:status|decline(?: [\w-]+)+)\z/;
}

# Copies every ledger of the working tree beside the record. A later copy of
# the same ledger replaces an earlier one.
sub save_ledgers {
	my ($cwd) = @_;
	my $top = StageLink::Branch::slashes($cwd);
	$top =~ s{/[^/]*\z}{} while !-e "$top/.git" && $top =~ m{/[^/]};
	my @files = StageLink::Branch::ledgers($top) or return;
	my $repo = StageLink::Branch::open_repo($top) or return;
	my $folder = "$repo->{common}/stage-link/ledgers";
	mkdir $_ for "$repo->{common}/stage-link", $folder;
	(my $branch = $repo->{branch} || 'detached') =~ s/[^\w.-]/-/g;
	for my $file (@files) {
		my ($plan) = $file =~ m{([^/]+)/progress\.md\z};
		my $text = StageLink::Settings::read_file($file);
		next if $text eq '';
		open my $out, '>:raw', "$folder/$branch.$plan.md" or next;
		print {$out} $text;
		close $out;
	}
}

# Finds what a command line brings into the default branch. It reads the plain
# forms that Claude writes and is no shell: quoted text and heredocs do not
# count, and a folder in a variable is taken for the main checkout, where a
# merge happens.
sub merges {
	my ($text, $dir) = @_;
	$text =~ s/<<-?[ \t]*(['"]?)(\w+)\1([^\n]*)\n.*?^[ \t]*\2[ \t]*$/$3/gms;
	$text =~ s/\@(['"])[ \t]*\r?\n.*?\r?\n\1\@/text/gs;
	$text =~ s/\\\r?\n/ /g;
	$text =~ s/'([^']*)'|"((?:[^"\\]|\\.)*)"/my $in = $1 \/\/ $2; $in =~ m{\A[\w.\/:\\~\@+-]+\z} ? $in : $in =~ \/^\$\/ ? '$X' : 'text'/ges;
	$text =~ s/(^|\s)#[^\n]*/$1/g;

	my %repo;
	my (%branch, %asked);
	my $repo_of = sub { return $repo{ $_[0] } //= StageLink::Branch::open_repo($_[0]) || 0 };
	for (split /[;&|\n(){}]+/, $text) {
		my @words = split ' ';
		shift @words while @words && $words[0] =~ /^(?:\w+=\S*|if|then|else|do|while|!|sudo|command|time|env)\z/;
		my $program = shift @words // next;
		if ($program =~ /^(?:cd|pushd|Set-Location)\z/i) {
			my ($to) = grep { !/^-/ } @words;
			$dir = folder($dir, $to, $repo_of) if defined $to;
			next;
		}
		if ($part eq 'gh' && $program =~ m{(?:^|/)gh(?:\.exe)?\z} && "@words" =~ /^pr merge\b(.*)/) {
			my $repo = $repo_of->($dir) or next;
			my ($name) = grep { /^[^-]/ } split ' ', $1;
			my $head = defined $name && $name !~ /^\$/ || !defined $name ? pull_request($dir, $name) : undef;
			judge($repo, $head // next, \%asked);
			next;
		}
		next if $part ne 'git' || $program !~ m{(?:^|/)git(?:\.exe)?\z};
		my $here = $dir;
		while (@words && $words[0] =~ /^-/) {
			my $option = shift @words;
			if ($option eq '-C') { $here = folder($dir, shift(@words) // '.', $repo_of) }
			elsif ($option eq '-c') { shift @words }
		}
		my $verb = shift @words // next;
		next if $verb !~ /^(?:checkout|switch|merge|push)\z/;
		my $repo = $repo_of->($here) or next;
		my $current = $branch{ $repo->{top} } // $repo->{branch};
		my @names;
		while (defined(my $word = shift @words)) {
			if ($verb eq 'merge' && $word =~ /^(?:-m|-F|-s|-X)\z/ || $verb eq 'push' && $word eq '-o') { shift @words }
			elsif ($word =~ /^--(?:abort|continue|quit|dry-run|delete)\z/ || $verb eq 'push' && $word =~ /^-[nd]\z/) { $verb = '' }
			elsif ($word =~ /^[^-\d]|^\d+[^>\d]/ && $word !~ /^[<>]/) { push @names, $word }
		}
		if ($verb eq 'checkout' || $verb eq 'switch') { $branch{ $repo->{top} } = $names[0] if @names == 1 }
		elsif ($verb eq 'merge') {
			if ($current eq $repo->{default}) { judge($repo, $_, \%asked) for @names }
		}
		elsif ($verb eq 'push') {
			shift @names;
			for my $spec (@names ? @names : $current) {
				my ($from, $to) = split /:/, $spec, 2;
				$from =~ s/^\+//;
				$from = $current if $from eq 'HEAD';
				next if ($to // $from) !~ m{^(?:refs/heads/)?\Q$repo->{default}\E\z};
				judge($repo, $from, \%asked, 'push');
			}
		}
	}
	return if !%asked;
	my $reason = 'stage-link: ' . join(' ', map { $asked{$_}{text} } sort keys %asked) . ' Confirm to go on without what is missing.';
	# change-review asks about an unreviewed commit too. There is one prompt, but
	# it shows the words of whichever hook was faster, so these come beside it.
	decide('ask', $reason, (grep { $_->{review} } values %asked) && $settings->{on}{'change-review'} ? $reason : undef);
}

sub folder {
	my ($from, $to, $repo_of) = @_;
	if ($to =~ /^\$|^text\z/) {
		my $repo = $repo_of->($from) or return $from;
		return $repo->{worktree} && $repo->{common} =~ m{(.+)/\.git\z} ? $1 : $from;
	}
	$to = StageLink::Branch::slashes($to);
	$to =~ s{^~(?=/|\z)}{$ENV{HOME} // '~'}e;
	return $to =~ m{^(?:/|[A-Za-z]:)} ? $to : "$from/$to";
}

sub pull_request {
	my ($dir, $name) = @_;
	my $out;
	eval {
		local $SIG{ALRM} = sub { die "timeout\n" };
		alarm 8;
		open my $saved, '>&', \*STDERR;
		open STDERR, '>', File::Spec->devnull;
		chdir $dir;
		open my $pipe, '-|', 'gh', 'pr', 'view', $name // (), '--json', 'headRefOid,headRefName,baseRefName', '--jq', '[.headRefOid,.headRefName,.baseRefName]|join(" ")';
		$out = <$pipe>;
		close $pipe;
		open STDERR, '>&', $saved;
		alarm 0;
	};
	my ($head, $branch, $base) = split ' ', $out // '';
	return defined $base ? [$head, $branch, $base] : undef;
}

sub judge {
	my ($repo, $what, $asked, $push) = @_;
	my ($tip, $branch) = ref $what ? @$what : ($what, $what);
	return if ref $what && $what->[2] ne $repo->{default};
	$branch =~ s{^(?:refs/heads/|(?:refs/remotes/)?origin/)}{};
	$tip = StageLink::Branch::git($repo->{dir}, 'rev-parse', '--verify', '--quiet', "$tip^{commit}") // return;
	my $base = $repo->{default};
	if ($push) {
		# What a merge brought in after its own question is settled.
		my $remote = StageLink::Branch::git($repo->{dir}, 'rev-parse', '--verify', '--quiet', "refs/remotes/origin/$base") // return;
		my @settled = map { $_->{commit} } grep { $_->{what} eq 'merge' } StageLink::Branch::notes($repo);
		return if !StageLink::Branch::git($repo->{dir}, 'rev-list', '--no-merges', '--ignore-missing', '-n', 1, $tip, '--not', $remote, @settled);
		$base = $remote;
	}
	my $look = StageLink::Branch::look($repo, $branch, $tip, $base);
	return if !$look->{commits};
	my @missing = map { $_->{id} } StageLink::Branch::missing($look, $settings->{on});
	StageLink::Branch::note($repo, $call->{session_id}, $tip, '-', 'merge', @missing ? "without @missing" : '');
	return if !@missing;
	my $left = $look->{left};
	my @away = map { "$_->[0]{id} ($_->[0]{plugin} is not on here)" } grep { $_->[1] eq 'not available' } StageLink::Branch::open_stages($look, $settings->{on});
	$asked->{$branch} = {
		review => scalar(grep { $_ eq 'review' } @missing),
		text => "$branch goes into $repo->{default} without these stages: " . join(', ', @missing) . '.'
			. (%$left ? ' Left out before with a yes: ' . join(', ', map { "$_ ($left->{$_})" } sort keys %$left) . '.' : '')
			. (@away ? ' Not available: ' . join(', ', @away) . '.' : ''),
	};
}
