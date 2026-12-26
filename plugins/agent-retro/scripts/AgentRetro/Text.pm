package AgentRetro::Text;

# Text of the history on its way to a report: times, short quotes, masking.

use strict;
use warnings;
use Exporter 'import';
use MIME::Base64 qw(decode_base64);
use POSIX ();
use Time::Local ();

our @EXPORT_OK = qw(epoch moment local_time quote name mask commas);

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

# Words that name a secret: DB_PASSWORD, jwtSecretKey, --api-key. Three of them
# are also ordinary words when they stand alone.
my $WORD = qr/secret|token|credentials?/i;
my $NAME = qr/(?:pass(?:word|wd|phrase)|(?<=_)pass|pwd|(?:api|access|private|auth|secret|token)[_-]?key|(?<=[\w-])(?<!per[_-])$WORD)(?:[_-]?key)?/i;
# A value in quotes, which can themselves be escaped, or one word.
my $VALUE = qr/(?!["'\\]*\[masked)(?:(\\?["'])(?:(?!\g{-1}).)+\g{-1}|[^\s"',;&\\]+)/;
my $IS = qr/\s*(?:=>|:=|={1,3}|:)\s*/;

# Whatever looks like a key, a token or a password.
sub mask {
	my ($text) = @_;
	$text =~ s/-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)/[masked]/gs;
	# In addresses: a user with or without a password, webhooks, signed links.
	$text =~ s{(://)(?!git@)([^/\s:@"']*:)?[^/\s@"']+@}{$1 . ($2 // '') . '[masked]@'}ge;
	$text =~ s{(https?://(?:[\w-]+\.)*(?:web)?hooks?\.[^\s"'<>/]+/)[^\s"'<>)]+}{$1\[masked]}gi;
	$text =~ s{(https?://[^\s"'<>]+/(?:web)?hooks?\w*/)(?=\d+/|(?:[^\s"'<>/]+/)*(?=[a-z_-]*\d)[\w-]{16})[^\s"'<>)]+}{$1\[masked]}gi;
	$text =~ s{(/bot)\d+:[\w-]+}{$1\[masked]}g;
	$text =~ s{([?&](?:key|sig|signature|auth|code|x-amz-\w+)=)[^&\s"'<>]+}{$1\[masked]}gi;
	$text =~ s{\b(Bearer\s+)(?=\S*\d|\S{16})[\w.~+/=-]{8,}}{$1\[masked]}gi;
	# What follows Basic is USER:PASSWORD in base64.
	$text =~ s{\b(Basic\s+)([\w+/]{6,}={0,2})}{ my ($basic, $value) = ($1, $2); $basic . (decode_base64($value) =~ /\A[^\x00-\x1f]*:/ ? '[masked]' : $value) }ge;
	$text =~ s{(\bAuthorization["']?\s*[:=]\s*(?:\\?["'])?Basic\s+)(?!\[masked)[^\s"'\\]+}{$1\[masked]}gi;
	$text =~ s/(\bAuthorization["']?\s*[:=]\s*+(?:\\?["'])?+)(?!(?:Basic|Bearer)\b|\[masked)[^"'\r\n\\]+/$1\[masked]/gi;
	$text =~ s/((?:^|\s)(?:-u|--user)[ =]["']?[^\s:"']+:)[^\s"']+/$1\[masked]/g;
	$text =~ s/((?:^|[\s"'])--?[\w-]*$NAME(?:\s+|=))(?!-)$VALUE/$1\[masked]/g;
	$text =~ s/($NAME\\?["']?$IS)$VALUE/$1\[masked]/g;
	$text =~ s/(\b(?:TOKEN|SECRET|CREDENTIALS?)=)$VALUE/$1\[masked]/g;
	$text =~ s/(\b$WORD\\?["']?$IS)(?=\\?["']|(?=[^\s"',;&\\]*\d)(?=[^\s"',;&\\]*[a-z])[^\s"',;&\\]{8})$VALUE/$1\[masked]/gi;
	$text =~ s/\b(?:sk|pk|rk|ghp|gho|ghu|ghs|ghr|github_pat|glpat|xox[abeoprs]|npm|hf)[-_][\w-]{16,}/[masked]/g;
	$text =~ s/\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|\bAIza[\w-]{30,}|\beyJ[\w-]{8,}\.[\w-]+(?:\.[\w-]*)?/[masked]/g;
	# Long runs of letters and digits without a word in them; with a slash only
	# when capitals and digits touch and no part is a word, as in a path.
	$text =~ s/(?<![A-Za-z0-9+_])(?=[A-Za-z+_]*\d)[A-Za-z0-9+_]{32,}={0,2}/[masked]/g;
	$text =~ s{(?<![\w+/.-])(?=[\w+/]*(?:[A-Z]\d|\d[A-Z]))(?=[\w+/]*[a-z])[A-Za-z0-9+/]{32,}={0,2}(?![\w.-])}{ my $run = $&; $run =~ m{(?:^|/)[A-Z]?[a-z]{2,}(?:/|\z)} ? $run : '[masked]' }ge;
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

# A name from the history (a model, a tool, a skill) for use inside a line: in
# backticks, without what could give it a meaning there.
sub name {
	my ($text, $longest) = @_;
	($text //= '') =~ tr/`|<>#*//d;
	return '`' . quote($text, $longest // 80) . '`';
}

sub commas {
	my $number = sprintf '%.0f', $_[0];
	1 while $number =~ s/^(-?\d+)(\d{3})/$1,$2/;
	return $number;
}

1;
