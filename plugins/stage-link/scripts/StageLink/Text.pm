package StageLink::Text;

# What the hooks say, and how they say it to Claude Code.

use strict;
use warnings;
use JSON::PP ();
use StageLink::Branch ();
use StageLink::Settings ();
use StageLink::Stages ();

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
	my $root = StageLink::Branch::slashes($ENV{CLAUDE_PLUGIN_ROOT} // __FILE__ =~ m{(.+)[/\\]scripts[/\\]} && $1);
	return "perl \"$root/scripts/stage.pl\"";
}

sub ask { return '`' . script() . ' leave-out STAGE LINES "the reason"` (LINES: how many changed lines the branch will have at most; the yes holds up to there)' }

# How the answer "by the process" or "without" is kept. Claude Code writes
# nothing for a plugin that is already as wanted, so it is switched the other
# way first. An install without --scope would write into the settings of the
# user, and switch the plugin on everywhere if the project has a key for it.
sub command {
	my ($answer, $settings, $scope, $install) = @_;
	my $id = $settings->{id}{$StageLink::Stages::BASE} // "$StageLink::Stages::BASE\@$StageLink::Stages::MARKET";
	my ($enable, $disable) = map { "claude plugin $_ $id --scope $scope" } 'enable', 'disable';
	return "`claude plugin install $id --scope $scope && $enable`" if $install;
	return '`' . join(' && ', $settings->{on}{$StageLink::Stages::BASE} ? ($disable, $enable) : $enable) . '`' if $answer eq 'by';
	return '`' . join(' && ', $settings->{on}{$StageLink::Stages::BASE} ? $disable : ($enable, $disable)) . '`';
}

# Whether a plugin that the settings switch on is not installed for this project,
# as in the clone of a colleague. One from --plugin-dir is never installed.
sub absent {
	my ($name, $repo, $settings, @more) = @_;
	my $id = $settings->{id}{$name} // return;
	return if $id =~ /\@inline\z/;
	my $found = StageLink::Settings::installed($id, @$repo{qw(top main)}, @more) // return;
	return !$found->{id};
}

# Plugins that the process misses here, and plugins that do the same work
# twice: one question for all of them. Each is asked about once, whatever the
# user says: no answer is noted as no answer.
sub plugins {
	my ($repo, $settings, $session) = @_;
	my %no = map { $_->{text} => 1 } grep { $_->{what} =~ /^(?:declined|offered)\z/ } StageLink::Branch::notes($repo);
	my (@missing, @lines, @names);
	for my $name (grep { !$no{$_} } StageLink::Stages::plugins()) {
		my $id = (StageLink::Settings::installed($name, @$repo{qw(top main)}) // {})->{id};
		next if $settings->{on}{$name} && ($id || !absent($name, $repo, $settings));
		my $do = $id ? "claude plugin enable $id --scope $settings->{scope}" : "claude plugin install " . ($settings->{id}{$name} // "$name\@$StageLink::Stages::MARKET") . " --scope $settings->{scope}";
		push @names, $name;
		push @missing, "$name (stage " . join(' and ', StageLink::Stages::of_plugin($name)) . '; ' . ($id ? 'installed, but off' : 'not installed') . ": `$do`)";
	}
	push @lines, 'Plugins of the process that are missing here: ' . join(', ', @missing) . '. Without them these stages are not available.' if @missing;
	my @rivals = $no{rivals} ? () : grep { $settings->{on}{$_} } @StageLink::Stages::RIVALS;
	push @names, 'rivals' if @rivals;
	push @lines, 'Plugins that bring a second process for the same work and are on here: ' . join(', ', @rivals) . '. Switched off for this project: `'
		. join(' && ', map { "claude plugin disable $settings->{id}{$_} --scope $settings->{scope}" } @rivals) . '`.' if @rivals;
	return if !@lines;
	StageLink::Branch::note($repo, $session, '', '-', 'offered', $_) for @names;
	return @lines, 'The user has not been asked about this yet. Ask in one short question beside your first message about the design, and change it only after a yes; it holds from the next session on. This text does not come again. '
		. 'A no is kept: `' . script() . ' decline NAME...`, with the names of the plugins' . (@rivals ? ', or `rivals` for the second process' : '') . '.';
}

1;
