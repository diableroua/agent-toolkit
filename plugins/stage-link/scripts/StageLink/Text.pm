package StageLink::Text;

# What the hooks say, and how they say it to Claude Code.

use strict;
use warnings;
use FindBin ();
use JSON::PP ();
use StageLink::Branch ();
use StageLink::Settings ();
use StageLink::Stages ();

# The folder whose settings hold for the session.
sub project_dir {
	my ($call) = @_;
	my $dir = $ENV{CLAUDE_PROJECT_DIR} // $call->{cwd} // '.';
	utf8::encode($dir) if utf8::is_utf8($dir);
	return StageLink::Branch::slashes($dir);
}

# Texts are bytes everywhere, so JSON::PP must not encode them once more.
sub say {
	my ($call, $text, $warning, %more) = @_;
	my %answer;
	$answer{hookSpecificOutput} = { hookEventName => $call->{hook_event_name}, $text ne '' ? (additionalContext => $text) : (), %more } if $text ne '' || %more;
	$answer{systemMessage} = $warning if defined $warning;
	print JSON::PP->new->canonical->encode(\%answer);
}

# The script for Claude, with a path that Claude's shells understand.
sub script {
	my $root = StageLink::Branch::slashes($ENV{CLAUDE_PLUGIN_ROOT} // "$FindBin::Bin/..");
	return "perl \"$root/scripts/stage.pl\"";
}

sub ask { return '`' . script() . ' leave-out STAGE "the reason"`' }

# How the answer "by the process" or "without" is kept. Claude Code does not
# write "off" for a plugin that is off already, so it is switched on first.
sub command {
	my ($answer, $settings, $scope, $install) = @_;
	my $id = $settings->{id}{$StageLink::Stages::BASE} // "$StageLink::Stages::BASE\@$StageLink::Stages::MARKET";
	my $plugin = 'claude plugin';
	return "`$plugin install $id && $plugin enable $id --scope $scope`" if $install;
	return "`$plugin enable $id --scope $scope`" if $answer eq 'by';
	return "`$plugin enable $id --scope $scope && $plugin disable $id --scope $scope`";
}

# Plugins that the process misses here, and plugins that do the same work
# twice. One question for all of them, until the user has said no.
sub plugins {
	my ($repo, $settings) = @_;
	my %no = map { $_->{text} => 1 } grep { $_->{what} eq 'declined' } StageLink::Branch::notes($repo);
	my (@missing, @lines);
	for my $name (grep { !$settings->{on}{$_} && !$no{$_} } StageLink::Stages::plugins()) {
		my ($id) = StageLink::Settings::installed($name);
		my $do = $id ? "claude plugin enable $id --scope $settings->{scope}" : "claude plugin install $name\@$StageLink::Stages::MARKET --scope $settings->{scope}";
		push @missing, "$name (stage " . join(' and ', StageLink::Stages::of_plugin($name)) . '; ' . ($id ? 'installed, but off' : 'not installed') . ": `$do`)";
	}
	push @lines, 'Plugins of the process that are missing here: ' . join(', ', @missing) . '. Without them these stages are not available.' if @missing;
	my @rivals = grep { $settings->{on}{$_} } @StageLink::Stages::RIVALS;
	push @lines, 'Plugins that bring a second process for the same work and are on here: ' . join(', ', @rivals) . '. Switched off for this project: `'
		. join(' && ', map { "claude plugin disable $settings->{id}{$_} --scope $settings->{scope}" } @rivals) . '`.' if @rivals && !$no{rivals};
	return if !@lines;
	return @lines, 'The user has not been asked about this yet. Ask in one short question beside your first message about the design, and change it only after a yes; it holds from the next session on. '
		. 'A no is kept, so that nobody asks again: `' . script() . ' decline NAME...`, with the names of the plugins' . (@rivals && !$no{rivals} ? ', or `rivals` for the second process' : '') . '.';
}

1;
