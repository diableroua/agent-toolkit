#!/usr/bin/env perl

# PreToolUse hook for the Bash tool, started for gather.pl. The skill may run
# that script without a question, but not to read files, or the history of
# folders, outside the project: a text that Claude read could lead it there.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use SpecSync::Json qw(decode encode);
use SpecSync::Project qw(top inside real_path);

local $/;
my $call = eval { decode(<STDIN> // '') } or exit 0;
my $command = ref $call->{tool_input} eq 'HASH' ? $call->{tool_input}{command} // '' : '';
exit 0 if $command !~ /gather\.pl/ || $command !~ /spec-sync/;

my $words = words_of($command);
# A mistake in here must not let the command pass.
my $why = $words ? eval { outside(@$words) // '' } // 'the command cannot be checked' : 'the command cannot be checked, as the shell changes it';
exit 0 if $why eq '';
print encode({
	hookSpecificOutput => {
		hookEventName => 'PreToolUse',
		permissionDecision => 'ask',
		permissionDecisionReason => "spec-sync gathers what the user wanted, and $why.",
	},
});

# The words of a command as bash would give them to it. Nothing when the shell
# would put something else in their place.
sub words_of {
	my ($text) = @_;
	my (@words, $word);
	while ($text =~ /\G(?:'([^']*)'|"((?:[^"\\]|\\.)*)"|\\(.)|([\s;|&<>()]+)|([^\s;|&<>()'"\\]+))/gcs) {
		my ($single, $double, $escaped, $between, $plain) = ($1, $2, $3, $4, $5);
		if (defined $between) { push @words, $word if defined $word; undef $word; next }
		return if ($double // $plain // '') =~ /[\$`]/ || ($plain // '') =~ /[~*?\[{]/;
		$double =~ s/\\([\\"\n])/$1/g if defined $double;
		$word .= $single // $double // $escaped // $plain;
	}
	return if (pos($text) // 0) < length $text;
	push @words, $word if defined $word;
	return \@words;
}

sub outside {
	my (@words) = @_;
	my (%given, @outside);
	while (@words) {
		my ($name, $value) = shift(@words) =~ /^--?(project|doc|spec|decisions|also|session)(?:=(.*))?\z/s or next;
		push @{ $given{$name} }, $value // shift(@words) // '';
	}
	my $project = real_path(top($given{project}[0] // return 'the project is not named'));
	for my $path (map { @{ $given{$_} || [] } } qw(doc spec decisions also)) {
		(my $plain = $path) =~ s/=\d{4}-\d\d-\d\d\z//;
		$plain =~ s/\@[0-9a-f]{7,40}\z//;
		# In the order in which gather.pl looks for them.
		my ($file) = grep { -e } $plain =~ m{^(?:[/\\]|[A-Za-z]:)} ? $plain : ("$project/$plain", ($call->{cwd} // '.') . "/$plain"), $plain;
		push @outside, $plain if !inside(real_path($file // $plain), $project);
	}
	return 'this reads outside the project: ' . join ', ', @outside if @outside;
	return 'this reads another session' if grep { $_ ne ($call->{session_id} // $_) } @{ $given{session} || [] };
	return undef;
}
