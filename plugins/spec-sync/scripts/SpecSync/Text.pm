package SpecSync::Text;

# Times and masking, copied from agent-retro: plugins cannot share files. Fix
# mistakes in both.

use strict;
use warnings;
use Exporter 'import';
use MIME::Base64 qw(decode_base64);
use POSIX ();
use Time::Local ();

our @EXPORT_OK = qw(epoch moment local_time mask cut);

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

# Words for a password in some languages, as bytes, in both cases where the
# letters are not Latin.
my $PASSWORD = qr/\b(?i:password|passphrase|passcode|passwort|kennwort|mot de passe|contrase\xc3\xb1a|senha|wachtwoord|has\xc5\x82o|parola|l\xc3\xb6senord)\b
	|(?:\xd0\x9f|\xd0\xbf)\xd0\xb0\xd1\x80\xd0\xbe\xd0\xbb(?:[\xd0\xd1][\x80-\xbf])+|\xe5\xaf\x86\xe7\xa0\x81|\xe5\xaf\x86\xe7\xa2\xbc|\xe3\x83\x91\xe3\x82\xb9\xe3\x83\xaf\xe3\x83\xbc\xe3\x83\x89|\xeb\xb9\x84\xeb\xb0\x80\xeb\xb2\x88\xed\x98\xb8/x;
# The entries of our own reports: "Sign-in with a password: D1, given up in M52".
my $ENTRY = qr/[DJMRS]\d{1,4}(?![\w-])/;
# What is said about a password instead of giving it. As bytes, like above.
my $ABOUT = qr/(?:(?i:required|optional|missing|invalid|incorrect|wrong|empty|none|null|undefined|unknown|unset|hidden|masked|hashed|encrypted|changed|expired|forgotten|string|text|true|false|yes|no
	|md5|sha-?\d+|[bs]crypt|argon2\w*|pbkdf2)|(?:не)?обязател[\x80-\xff]+|неверн[\x80-\xff]+|пуст[\x80-\xff]+|забыт[\x80-\xff]*|скрыт[\x80-\xff]*|нет|да)(?![\w\x80-\xff-])/x;
# What can stand between it and the value: "is", a colon, a dash, or nothing.
my $SAYS = qr/[ \t]*(?:[:=]|\xef\xbc\x9a|-|\xe2\x80[\x93\x94]|(?<![\w])(?i:is|was|ist|lautet|es|est|\xc3\xa9|\xc3\xa8|to|\xd1\x8d\xd1\x82\xd0\xbe)(?![\w\x80-\xff])[ \t]*:?)?[ \t]*/;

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
	# Not "password: at least 12 characters", where words without a digit go on.
	$text =~ s/($NAME\\?["']?$IS)(?!(?<=:\s)(?:$ENTRY|$ABOUT|[a-z]+(?:[ \t]+[^\s"']+){2}))$VALUE/$1\[masked]/g;
	# In a sentence only a value with letters and digits, which is no algorithm.
	$text =~ s/($PASSWORD$SAYS["'`]?)(?!\[masked|1Password\b|(?i:sha|md|base|utf|argon|pbkdf|scrypt|bcrypt|aes|rsa|v)-?\d)(?=[^\s\d]*\d)(?=[^\sA-Za-z\x80-\xff]*[A-Za-z\x80-\xff])[^\s"'`,;]{6,}/$1\[masked]/g;
	$text =~ s/($PASSWORD[ \t]*(?:[:=]|\xef\xbc\x9a)[ \t]*)(?!\[masked|$ENTRY|$ABOUT)[^\s"'`,;]{4,}[ \t]*$/$1\[masked]/mg;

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

# At most $longest letters of a text in UTF-8 bytes, and whether it was cut.
sub cut {
	my ($text, $longest) = @_;
	return ($text, 0) if length $text <= $longest;
	utf8::decode($text);
	my $over = length($text) - $longest;
	$text = substr $text, 0, $longest if $over > 0;
	utf8::encode($text);
	return ($text, $over > 0 ? $over : 0);
}

1;
