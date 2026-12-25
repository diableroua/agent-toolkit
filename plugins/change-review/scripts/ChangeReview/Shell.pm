package ChangeReview::Shell;

# Splits a Bash or PowerShell command line into the simple commands it would
# run. Text that is only quoted, a comment or the body of a heredoc stays an
# argument or disappears; $(...) and backticks are commands of their own.

use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(run_through);

# Marks a part of a word that only the shell knows, such as a variable.
our $UNKNOWN = "\0";

# Calls $handler->(\@words, $scope) for each command in order. $scope is a hash
# that lives as long as the shell: a subshell gets a copy.
sub run_through {
	my ($text, $powershell, $scope, $handler) = @_;
	my $state = { text => $text, at => 0, ps => $powershell, handler => $handler };
	read_list($state, $scope, '') while $state->{at} < length $text;
}

sub read_list {
	my ($s, $scope, $end) = @_;
	my (@words, $word, $skip, @heredocs);
	my $ps = $s->{ps};
	my $add = sub { $word = ($word // '') . $_[0] };
	my $end_word = sub {
		if (defined $word) { $skip ? ($skip = 0) : push @words, $word }
		undef $word;
	};
	my $end_command = sub {
		$end_word->();
		$skip = 0;
		$s->{handler}->([@words], $scope) if @words;
		@words = ();
	};

	for ($s->{text}) {
		pos = $s->{at};
		my $nested = sub {
			my ($closing, $inner) = @_;
			$s->{at} = pos;
			read_list($s, $inner, $closing);
			pos = $s->{at};
		};
		while (pos() < length) {
			if ($ps && /\G\@(['"])[ \t]*\r?\n(.*?)\r?\n\1\@/gcs) { $add->($2) }
			elsif ($ps && /\G`(.)/gcs) { $add->($1 eq "\n" ? '' : $1) }
			elsif (!$ps && /\G\\\r?\n/gc) { }
			elsif (!$ps && /\G\\(.)/gcs) { $add->($1) }
			elsif ($ps && /\G'((?:[^']|'')*)'/gc) { (my $t = $1) =~ s/''/'/g; $add->($t) }
			elsif (/\G\$?'([^']*)'/gc) { $add->($1) }
			elsif (/\G"/gc) {
				$add->('');
				while (pos() < length) {
					if (/\G"/gc) { last }
					elsif ($ps && /\G`(.)/gcs) { $add->($1) }
					elsif (!$ps && /\G\\(["\\\$`])/gc) { $add->($1) }
					elsif (/\G\$\(/gc) { $nested->(')', {%$scope}); $add->($UNKNOWN) }
					elsif (!$ps && /\G`([^`]*)`/gc) { run_through($1, $ps, {%$scope}, $s->{handler}); $add->($UNKNOWN) }
					elsif (/\G\$(?:\{[^}]*\}|[\w:]+|[?@*#!\$])/gc) { $add->($UNKNOWN) }
					elsif (/\G(.)/gcs) { $add->($1) }
				}
			}
			elsif (/\G[\$<>]\(/gc) { $nested->(')', {%$scope}); $add->($UNKNOWN) }
			elsif (!$ps && /\G`([^`]*)`/gc) { run_through($1, $ps, {%$scope}, $s->{handler}); $add->($UNKNOWN) }
			elsif (/\G\$(?:\{[^}]*\}|[\w:]+|[?@*#!\$])/gc) { $add->($UNKNOWN) }
			elsif (!$ps && /\G<<<[ \t]*/gc) { $end_word->(); $skip = 1 }
			elsif (!$ps && /\G<<-?[ \t]*(?:'([^']*)'|"([^"]*)"|\\?([^\s;&|<>()]+))/gc) {
				$end_word->();
				push @heredocs, $1 // $2 // $3;
			}
			elsif (/\G&?[<>]+\|?(?:&[\d-]*)?/gc) {
				my $complete = $& =~ /&[\d-]+\z/;
				undef $word if defined $word && $word =~ /^\d\z/;
				$end_word->();
				$skip = !$complete;
			}
			elsif (!defined $word && /\G#[^\n]*/gc) { }
			elsif (/\G\r?\n/gc) {
				$end_command->();
				for my $mark (splice @heredocs) { /\G.*?^\t*\Q$mark\E[ \t]*\r?$/gcms or pos = length }
			}
			elsif (/\G(?:&&|\|\||[;|&])/gc) { $end_command->() }
			elsif (/\G\(/gc) {
				$end_command->();
				$nested->(')', {%$scope});
			}
			elsif (/\G\)/gc) {
				$end_command->();
				if ($end eq ')') { $s->{at} = pos; return }
			}
			elsif ($ps && /\G[{}]/gc) { $end_command->() }
			elsif (/\G[ \t]+/gc) { $end_word->() }
			elsif (/\G([^\s\\'"`\$<>;&|(){}#]+|.)/gcs) { $add->($1) }
		}
		$s->{at} = length;
	}
	$end_command->();
}

1;
