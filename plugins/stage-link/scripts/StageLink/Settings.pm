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

sub of_user { return lc "$_[0]/.claude" eq lc(home() =~ s{\\}{/}gr) }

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
	# In a repository of the home folder this is the file of the user: no answer.
	$project = {} if of_user($dir);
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

# The settings for a folder, if its repository is developed by the process. The
# project of the session does not count: a command can work in another one. The
# answer stands in the folder, one above it up to the top of the repository, or
# the main checkout of a worktree. Starts no git, as most calls end here.
sub of {
	my ($dir) = @_;
	return if ($ENV{STAGE_LINK} // '') eq 'off';
	($dir = $dir) =~ s{\\}{/}g;
	$dir =~ s{(?<=.)/+\z}{};
	my @folders = $dir;
	while (!-e "$folders[-1]/.git") {
		push @folders, $folders[-1] =~ m{(.*[^/:])/[^/]+\z} ? $1 : return;
	}
	my ($main) = read_file("$folders[-1]/.git") =~ m{^gitdir:\s*(.+)/\.git/worktrees/};
	push @folders, $main =~ m{^(?:/|[A-Za-z]:)} ? $main : "$folders[-1]/$main" if defined $main;
	for my $settings (map { look($_) } @folders) {
		next if !defined $settings->{answer};
		return $settings->{answer} ? $settings : undef;
	}
	return;
}

# Whether nobody can answer a question: "claude -p" and programs of the Agent
# SDK start sessions as sdk-cli, sdk-ts and sdk-py. Hosts with a person before
# them give names of their own. A hook gets no better sign than this one.
sub alone { return ($ENV{CLAUDE_CODE_ENTRYPOINT} // '') =~ /^sdk-|github-action/ || ($ENV{CI} // '') =~ /^(?:true|1)\z/i }

# The id and version of a plugin (a name or an id) that is installed for one of
# these folders: for the user, or for that project. An install of another
# project does not load here. From a file that Claude Code does not document:
# undef when it cannot be read, as nothing is known then.
sub installed {
	my ($name, @folders) = @_;
	require JSON::PP;
	my $all = eval { JSON::PP->new->utf8->decode(read_file(($ENV{CLAUDE_CODE_PLUGIN_CACHE_DIR} // home() . '/plugins') . '/installed_plugins.json'))->{plugins} } or return undef;
	my %here = map { lc(s{\\}{/}gr) => 1 } grep { defined } @folders;
	for my $id (grep { $_ eq $name || /^\Q$name\E\@/ } sort keys %$all) {
		for my $install (ref $all->{$id} eq 'ARRAY' ? @{ $all->{$id} } : ()) {
			return { id => $id, version => $install->{version} } if ($install->{scope} // 'user') =~ /^(?:user|managed)\z/ || $here{ lc(($install->{projectPath} // '') =~ s{\\}{/}gr) };
		}
	}
	return {};
}

1;
