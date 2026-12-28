package ChangeReview::Cage;

# Decides which shell commands the agents of the review before a merge may run.
# They work in a copy of the code; the reviewer of one task does not, and has
# rules of its own in TaskRules. This stops mistakes, not a program bent on
# getting out.

use strict;
use warnings;
use Exporter 'import';
use ChangeReview::Git qw(slashes);
use ChangeReview::Shell qw(run_through program nested);

our @EXPORT_OK = qw(%FORBIDDEN %INSTALLER %WRITER denied installs);

our %FORBIDDEN = map { $_ => 1 } qw(
	git gh hub svn hg claude
	curl wget ssh scp sftp rsync ftp telnet nc invoke-webrequest invoke-restmethod
	docker podman kubectl helm terraform ansible aws gcloud az systemctl service launchctl
	rm rmdir del rd remove-item mklink ln shutdown kill pkill killall taskkill
);
our %INSTALLER = map { $_ => 1 } qw(npm pnpm yarn bun deno pip pip3 pipx uv poetry conda cargo gem bundle composer go brew apt apt-get dnf choco winget);

our %WRITER = map { $_ => 1 } qw(cp mv tee touch truncate chmod chown install dd patch set-content add-content out-file copy-item move-item new-item);
my $LINKED = qr{(?<![\w.-])(?:node_modules|\.venv|venv|vendor)(?:/|\z|(?=["'\s]))};

# Returns the hook's JSON: a refusal, or nothing.
sub answer {
	my ($input) = @_;
	return '' if !eval { require JSON::PP; 1 };
	my $call = eval { JSON::PP->new->utf8->decode($input) } or return '';
	my $why = refusal($call->{tool_input}{command} // '', $call->{cwd} // '');
	return defined $why ? denied($why) : '';
}

sub denied {
	my ($why) = @_;
	return JSON::PP->new->utf8->canonical->encode({
		hookSpecificOutput => {
			hookEventName => 'PreToolUse', permissionDecision => 'deny', permissionDecisionReason => $why,
		},
	});
}

# These check the installed packages before they run a tool, and install when
# they think that something is missing or was moved.
sub relinks {
	my ($program, @args) = @_;
	return 0 if @args == 1 && $args[0] =~ /^(?:-v|-V|--version)\z/;
	return 1 if $program =~ /^(?:pnpm|pnpx|yarn|yarnpkg|bunx|corepack|poetry|pipenv|pdm|hatch|rye|uvx)\z/;
	return !grep { $_ eq '--no-sync' } @args if $program eq 'uv' && grep { $_ eq 'run' } @args;
	return !grep { /^--no(?:-install)?\z/ } @args if $program eq 'npm' && ($args[0] // '') =~ /^(?:exec|x)\z/;
	return 0;
}

# npm --prefix web ci: the word may follow the value of an option.
sub installs {
	my @words = grep { !/^-/ } @_;
	return if !@words || $words[0] =~ /^(?:run|exec|test)\z/;
	return grep { defined && /^(?:i|ci|install|add|remove|uninstall|update|upgrade|sync|get|link|publish|dlx|x|create|init)\z/ } @words[0, 1];
}

sub refusal {
	my ($command, $project) = @_;
	return 'Begin every command with cd "FOLDER" && where FOLDER is the one after "Code:" or "Second copy" in change.md.'
		if $command !~ m{^\s*cd\s+(["']?)[^"'&;|\n]*[/\\]change-review[/\\](?:copy|code)-\w{8}[^"'&;|\n]*\1\s*(?:&&|;|\n)};
	(my $plain = lc slashes($command)) =~ s{//+}{/}g;
	my $home = lc slashes($project);
	(my $unix = $home) =~ s{^([a-z]):}{/$1};
	for my $path (grep { length > 3 && !m{/change-review/} } $home, $unix) {
		return 'Stay in the copy of the code: the project itself is not for you to run or change.'
			if $plain =~ m{(?<![\w.])\Q$path\E(?![\w.-])} && $plain !~ m{\Q$path\E/\S*change-review/};
	}
	return 'Session transcripts, settings and the request are not part of your material.'
		if $plain =~ m{\.claude(?:/|\b)} && $plain !~ m{^\s*cd\s+\S*\.claude} || $plain =~ m{/request-\w{8}\b};

	return 'Installed dependencies are not yours to change: other agents use them. Do not write into them or work inside them.'
		if $plain =~ m{>\s*["']?[^\s"';&|]*$LINKED} || $plain =~ m{(?:^|[\n;&|])\s*cd\s+["']?[^"';&|\n]*$LINKED};

	my $why;
	my $check;
	$check = sub {
		my ($program, @args) = program(@{ $_[0] }) or return;
		if (my ($text, $powershell) = nested($program, @args)) { run_through($text, $powershell, {}, $check) }
		$why //= 'Installed dependencies are not yours to change: other agents use them.'
			if ($WRITER{$program} || $program =~ /^(?:sed|perl|ruby)\z/ && grep { /^-\w*i/ || /^--in-place/ } @args)
			&& grep { slashes($_) =~ $LINKED } @args;
		$why //= "$program is not for this review: no git, no network, no services, and nothing is deleted."
			if $FORBIDDEN{$program};
		$why //= "$program may install before it runs anything. Call the tool itself, in the folder of the package:"
			. ' node_modules/.bin/NAME, or the Python of the virtual environment with -m NAME. npm run and npm test work too.'
			if relinks($program, @args);
		$why //= 'Install and publish nothing. If a dependency is missing, check by reading and say so (npx only with --no).'
			if $INSTALLER{$program} && installs(@args) || $program eq 'npx' && !grep { /^--no(?:-install)?\z/ } @args;
	};
	run_through($command, 0, {}, $check);
	return $why;
}

1;
