package AgentRetro::Text;

# Text of the history on its way to a report: times, short quotes, masking.

use strict;
use warnings;
use Exporter 'import';
use POSIX ();
use Time::Local ();

our @EXPORT_OK = qw(epoch moment local_time quote mask commas);

# Seconds of a UTC time as the history writes it.
sub epoch {
	my ($iso) = @_;
	return undef if ($iso // '') !~ /^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)/;
	return eval { Time::Local::timegm($6, $5, $4, $3, $2 - 1, $1) };
}

# Seconds of a time given by the user: a day or a time of this computer's time
# zone, or a UTC time ending with Z. As the end of a period a day counts whole.
sub moment {
	my ($text, $end) = @_;
	return epoch($text) if $text =~ /Z\z/;
	my ($year, $month, $day, $hour, $minute, $second) =
		$text =~ /^(\d{4})-(\d\d)-(\d\d)(?:[T ](\d\d):(\d\d)(?::(\d\d))?)?\z/ or return undef;
	return undef if $month < 1 || $month > 12 || $day < 1 || $day > 31;
	$day++ if $end && !defined $hour;
	return POSIX::mktime($second // 0, $minute // 0, $hour // 0, $day, $month - 1, $year - 1900, 0, 0, -1);
}

sub local_time { return POSIX::strftime('%Y-%m-%d %H:%M', localtime $_[0]) }

# Whatever looks like a key, a token or a password.
sub mask {
	my ($text) = @_;
	$text =~ s/-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)/[masked]/gs;
	$text =~ s{(://[^/\s:@]*:)[^/\s@]+@}{$1\[masked]@}g;
	$text =~ s/\b((?:Bearer|Basic)\s+)(?=\S*\d)[\w.~+\/=-]{8,}/$1\[masked]/gi;
	$text =~ s/((?:password|passwd|passphrase|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credentials?)["']?\s*[:=]\s*["']?)(?!\[masked)[^\s"',;&]{4,}/$1\[masked]/gi;
	$text =~ s/\b(?:sk|pk|rk|ghp|gho|ghu|ghs|ghr|github_pat|glpat|xox[abeoprs]|npm|hf)[-_][\w-]{16,}/[masked]/g;
	$text =~ s/\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|\bAIza[\w-]{30,}|\beyJ[\w-]{8,}\.[\w-]+(?:\.[\w-]*)?/[masked]/g;
	# Long runs of letters and digits without a word in them.
	$text =~ s/(?<![A-Za-z0-9+_])(?=[A-Za-z+_]*\d)[A-Za-z0-9+_]{32,}={0,2}/[masked]/g;
	return $text;
}

# One masked line of at most $longest letters. Masked before it is cut, as half
# a key does not look like one.
sub quote {
	my ($text, $longest) = @_;
	$text //= "";
	# A long output need not be searched to its end; a letter is not cut in half.
	if (length $text > 20 * $longest + 2000) {
		$text = substr $text, 0, 20 * $longest + 2000;
		$text =~ s{[\xc0-\xff][\x80-\xbf]*\z}{};
	}
	$text = mask($text);
	$text =~ s/\e\[[\d;?]*[A-Za-z]//g;
	utf8::decode($text);
	$text =~ s/[\s\x00-\x1f\x7f]+/ /g;
	$text =~ s/^ | \z//g;
	$text = substr($text, 0, $longest - 1) . "\x{2026}" if length $text > $longest;
	utf8::encode($text);
	return $text;
}

sub commas {
	my $number = sprintf '%.0f', $_[0];
	1 while $number =~ s/^(-?\d+)(\d{3})/$1,$2/;
	return $number;
}

1;
