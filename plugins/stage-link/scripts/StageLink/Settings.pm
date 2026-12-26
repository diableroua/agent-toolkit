package StageLink::Settings;

# Which plugins are on for a project, from the settings files and without
# starting anything. The answer to "by the process or without it" is the key of
# Superpowers in the project's own settings: true, false, or not there yet.

use strict;
use warnings;
use StageLink::Stages ();

sub read_file {
	my ($path) = @_;
	open my $in, '<:raw', $path or return '';
	local $/;
	return <$in> // '';
}

sub home { return $ENV{CLAUDE_CONFIG_DIR} // (($ENV{HOME} // $ENV{USERPROFILE} // '') . '/.claude') }

# The plugins that a settings file switches: name => [id, on].
sub keys_of {
	my ($path) = @_;
	my %keys;
	my $text = read_file($path);
	$keys{$2} = [$1, $3 eq 'true' ? 1 : 0] while $text =~ /"(([\w.-]+)\@[\w.-]+)"\s*:\s*(true|false)/g;
	return \%keys;
}

# A project folder: the answer of its own settings (undef when not given), and
# every plugin as it is in force there.
sub look {
	my ($dir) = @_;
	my ($user, $project, $local) = map { keys_of($_) } home() . '/settings.json', "$dir/.claude/settings.json", "$dir/.claude/settings.local.json";
	my %plugin = (%$user, %$project, %$local);
	my $own = $local->{$StageLink::Stages::BASE} // $project->{$StageLink::Stages::BASE};
	return {
		answer => $own ? $own->[1] : undef,
		# Where the answer stands, and with it everything else about the process.
		scope => $project->{$StageLink::Stages::BASE} && !$local->{$StageLink::Stages::BASE} ? 'project' : 'local',
		on => { map { $_ => 1 } grep { $plugin{$_}[1] } keys %plugin },
		id => { map { $_ => $plugin{$_}[0] } keys %plugin },
	};
}

# The folder whose settings hold for the session.
sub dir { (my $dir = $ENV{CLAUDE_PROJECT_DIR} // '.') =~ s{\\}{/}g; return $dir }

# The settings, if the process is on here.
sub on {
	my $dir = shift // dir();
	return if ($ENV{STAGE_LINK} // '') eq 'off';
	my $settings = look($dir);
	return $settings->{on}{$StageLink::Stages::BASE} ? $settings : undef;
}

# The id and version of an installed plugin, from a file that Claude Code does
# not document: when it cannot be read, nothing is known and nothing is said.
sub installed {
	my ($name) = @_;
	my $text = read_file(($ENV{CLAUDE_CODE_PLUGIN_CACHE_DIR} // home() . '/plugins') . '/installed_plugins.json');
	return $text =~ /"(\Q$name\E\@[\w.-]+)"\s*:\s*\[\s*\{[^\[\]]*?"version"\s*:\s*"([^"]*)"/ ? ($1, $2) : ();
}

1;
