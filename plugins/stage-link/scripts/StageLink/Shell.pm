package StageLink::Shell;

# Copied from change-review (scripts/ChangeReview/Shell.pm), as each plugin is
# installed alone. A test compares the two, so change both.
#
# Splits a Bash or PowerShell command line into the simple commands it would
# run. Text that is only quoted, a comment or the body of a heredoc stays an
# argument or disappears; $(...) and backticks are commands of their own.

use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(run_through program nested);

# Marks a part of a word that only the shell knows, such as a variable.
our $UNKNOWN = "\0";

# Calls $handler->(\@words, $scope) for each command in order. $scope is a hash
# that lives as long as the shell: a subshell gets a copy.
# If it has a code reference as {redirect}, that is called with the target and
# $scope for each redirection of output to a file.
sub run_through {
	my ($text, $powershell, $scope, $handler) = @_;
	my $state = { text => $text, at => 0, ps => $powershell, handler => $handler };
	read_list($state, $scope, '') while $state->{at} < length $text;
}

# Programs that start another one, with their options whose value is the next word.
my %STARTER = (
	timeout => qr/^(?:-[ks]|--kill-after|--signal)\z/,
	nice => qr/^(?:-n|--adjustment)\z/,
	env => qr/^(?:-[uC]|--unset|--chdir)\z/,
	sudo => qr/^(?:-[ugpCDRTUrt]|--(?:user|group|prompt|close-from|chdir|chroot|command-timeout|other-user|role|type))\z/,
	time => qr/^(?:-[fo]|--format|--output)\z/,
	stdbuf => qr/^(?:-[ioe]|--input|--output|--error)\z/,
	nohup => qr/(?!)/,
	setsid => qr/(?!)/,
);

# The program a command really starts and its arguments, without what only
# stands before it: "FOO=1 sudo /usr/bin/git.exe push" is git, push.
sub program {
	my @words = @_;
	while (@words) {
		my $first = $words[0];
		(my $name = lc $first) =~ s{.*[/\\]}{};
		$name =~ s/\.exe\z//;
		if ($first =~ /^(?:if|then|else|elif|do|while|until|!|\{|\}|command|exec|builtin|-\w+)\z/
			|| $first =~ /^[A-Za-z_]\w*\+?=/) { shift @words }
		elsif (my $valued = $STARTER{$name}) {
			shift @words;
			while (@words && $words[0] =~ /^-/) {
				my $option = shift @words;
				# env -S "git push" has the command in one word.
				if ($name eq 'env' && $option =~ /^(?:-S|--split-string(?:=|\z))(.*)/s) { unshift @words, split ' ', length $1 ? $1 : shift(@words) // '' }
				elsif ($option =~ $valued) { shift @words }
			}
			# The time.
			shift @words if $name eq 'timeout';
		}
		else { last }
	}
	return if !@words;
	(my $program = lc shift @words) =~ s{.*[/\\]}{};
	$program =~ s/\.exe\z//;
	return ($program, @words);
}

# The command line inside "bash -c ..." or "eval ...", and whether it is for
# PowerShell; nothing for other programs.
sub nested {
	my ($program, @words) = @_;
	return ("@words", 0) if $program eq 'eval';
	return if $program !~ /^(?:bash|sh|zsh|dash|pwsh|powershell)\z/;
	for my $i (0 .. $#words - 1) {
		return ($words[ $i + 1 ], $program =~ /^p/ ? 1 : 0) if $words[$i] =~ /^-(?:[a-z]*c|command)\z/i;
	}
	return;
}

sub read_list {
	my ($s, $scope, $end) = @_;
	my (@words, $word, $skip, $test, @heredocs);
	my $ps = $s->{ps};
	my $add = sub { $word = ($word // '') . $_[0] };
	my $end_command;
	my $end_word = sub {
		my $done;
		if (defined $word) {
			if (!$skip) {
				# After [[ ]] the next command may begin at once: "if [[ -f x ]] then rm x".
				$test = 1 if !$ps && $word eq '[[' && "@words" =~ /^(?:(?:if|elif|while|until|then|else|do|time|!|\{)(?: |\z))*\z/;
				$done = $test && $word eq ']]';
				push @words, $word;
			}
			elsif ($skip eq 'output' && $scope->{redirect}) { $scope->{redirect}->($word, $scope) }
			$skip = 0;
		}
		undef $word;
		if ($done) {
			$test = 0;
			$end_command->();
		}
	};
	$end_command = sub {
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
					elsif (!$ps && /\G\$\(\([^()`]*\)\)/gc) { $add->($UNKNOWN) }
					elsif (/\G\$\(/gc) { $nested->(')', {%$scope}); $add->($UNKNOWN) }
					elsif (!$ps && /\G`([^`]*)`/gc) { run_through($1, $ps, {%$scope}, $s->{handler}); $add->($UNKNOWN) }
					elsif (/\G\$(?:\{[^}]*\}|[\w:]+|[?@*#!\$])/gc) { $add->($UNKNOWN) }
					elsif (/\G(.)/gcs) { $add->($1) }
				}
			}
			# Arithmetic, where > compares.
			elsif (!$ps && /\G\$\(\([^()`]*\)\)/gc) { $add->($UNKNOWN) }
			elsif (/\G[\$<>]\(/gc) { $nested->(')', {%$scope}); $add->($UNKNOWN) }
			elsif (!$ps && /\G`([^`]*)`/gc) { run_through($1, $ps, {%$scope}, $s->{handler}); $add->($UNKNOWN) }
			elsif (/\G\$(?:\{[^}]*\}|[\w:]+|[?@*#!\$])/gc) { $add->($UNKNOWN) }
			elsif (!$ps && /\G<<<[ \t]*/gc) { $end_word->(); $skip = 1 }
			elsif (!$ps && /\G<<-?[ \t]*(?:'([^']*)'|"([^"]*)"|\\?([^\s;&|<>()]+))/gc) {
				$end_word->();
				push @heredocs, $1 // $2 // $3;
			}
			# So it does between [[ and ]].
			elsif (!$ps && /\G(?=[<>])/ && ("@words " . ($word // '') . ' ') =~ /^(?:(?:if|elif|while|until|!) )*\[\[ (?!.*\]\] )/s && /\G[<>]/gc) { $end_word->() }
			elsif (/\G&?[<>]+\|?(?:&[\d-]*)?/gc) {
				my $sign = $&;
				undef $word if defined $word && $word =~ /^\d\z/;
				$end_word->();
				$skip = $sign =~ /&[\d-]+\z/ ? 0 : $sign =~ />/ ? 'output' : 'input';
			}
			elsif (!defined $word && /\G#[^\n]*/gc) { }
			elsif (/\G\r?\n/gc) {
				$end_command->();
				for my $mark (splice @heredocs) { /\G.*?^\t*\Q$mark\E[ \t]*\r?$/gcms or pos = length }
			}
			elsif (/\G(?:&&|\|\||[;|&])/gc) { $end_command->() }
			# (( i > 3 )) compares too. Two words side by side are no arithmetic, but a
			# command that sh runs in a subshell of a subshell.
			elsif (!$ps && /\G\(\((?![^()]*[\w\]]\s+[\w\$])[\w\s\$?#<>=!+*\/%&|^~,:;\[\]-]*[\w\]?#+-]\s*\)\)/gc) {
				$add->($UNKNOWN);
				# As after [[ ]]. But !((a|b)) is a pattern for names.
				$end_command->() if $word !~ /[?*+\@!]\0\z/;
			}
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
