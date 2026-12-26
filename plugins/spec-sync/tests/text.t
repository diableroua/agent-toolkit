use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;
use SpecSync::Json qw(encode decode);
use SpecSync::Text qw(mask cut moment epoch);

# The full tests of masking and JSON are in agent-retro, where they come from.

is_deeply(decode('{"a":[1,-2.5,true,null],"b":"\u0416\n\ud83d\ude00"}'), { a => [1, -2.5, 1, undef], b => "\xd0\x96\n\xf0\x9f\x98\x80" }, 'JSON is read');
ok(!eval { decode($_); 1 }, "refuses $_") for '{"a":1', '[1,]', '"open', 'nul';
is_deeply(decode(encode({ t => "a\"\\\n\x01" })), { t => "a\"\\\n\x01" }, 'and written');

my $random = 'Ab3dE6gH' x 5;
like(mask("before $_ after"), qr/^before .*\[masked\] after$/, substr $_, 0, 10) for "ghp_$random", "sk-ant-$random", 'AKIA' . 'ABCDEFGH12345678', 'password: hunter2';
is(mask($_), $_, "leaves: $_") for 'the token budget', 'apps/web/src/components/Button.tsx', 'R4: 12 passed', 'commit 0e13d17f2c';
sub bytes { my ($text) = @_; utf8::encode($text); return $text }
is(mask(bytes($_->[0])), bytes($_->[1]), 'password in words: ' . bytes($_->[0])) for (
	['the password is hunter2horse, change it', 'the password is [masked], change it'], ['Password hunter2horse works', 'Password [masked] works'],
	['password: requiredness', 'password: [masked]'], ['PASSWORD=required', 'PASSWORD=[masked]'], ['the password is "hunter2horse"', 'the password is "[masked]"'], ["password: swordfish\nnext line", "password: [masked]\nnext line"],
	["\x{43f}\x{430}\x{440}\x{43e}\x{43b}\x{44c}: qwerty123", "\x{43f}\x{430}\x{440}\x{43e}\x{43b}\x{44c}: [masked]"],
	["\x{41f}\x{430}\x{440}\x{43e}\x{43b}\x{44c} \x{2014} qwerty123.", "\x{41f}\x{430}\x{440}\x{43e}\x{43b}\x{44c} \x{2014} [masked]"],
	["\x{43f}\x{430}\x{440}\x{43e}\x{43b}\x{44c}: swordfish", "\x{43f}\x{430}\x{440}\x{43e}\x{43b}\x{44c}: [masked]"],
	["la contrase\x{f1}a es hunter2horse", "la contrase\x{f1}a es [masked]"], ['das Passwort ist hunter2horse', 'das Passwort ist [masked]'],
	["\x{5bc6}\x{7801}\x{ff1a}hunter2horse", "\x{5bc6}\x{7801}\x{ff1a}[masked]"],
);
is(mask(bytes($_)), bytes($_), 'leaves: ' . bytes($_)) for 'password: at least 12 characters', 'Sign-in with a password: D1, given up in M52', 'password: M142', 'Password: required', 'Password: bcrypt', 'password: optional, 12 characters', 'the password to 1Password', "\x{41f}\x{430}\x{440}\x{43e}\x{43b}\x{44c}: \x{43e}\x{431}\x{44f}\x{437}\x{430}\x{442}\x{435}\x{43b}\x{435}\x{43d}", 'the password is too short', 'hash the password with sha256', 'a password of 12 characters',
	'password sha256 hash', 'reset the password in 2 days', "\x{43f}\x{430}\x{440}\x{43e}\x{43b}\x{44c} \x{43e}\x{442} 12 \x{441}\x{438}\x{43c}\x{432}\x{43e}\x{43b}\x{43e}\x{432}";
is(mask("x\n-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----\ny"), "x\n[masked]\ny");

is_deeply([cut("\xd0\x96" x 5, 3)], ["\xd0\x96" x 3, 2], 'letters are counted, not bytes');
is_deeply([cut('abc', 3)], ['abc', 0]);
is(moment('2026-03-10'), 1773100800);
is(moment('2026-13-10'), undef);
is(epoch('2026-03-10T00:00:01.500Z'), 1773100801);

done_testing();
