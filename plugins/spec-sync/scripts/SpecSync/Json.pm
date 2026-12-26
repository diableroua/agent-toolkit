package SpecSync::Json;

# Copied from agent-retro: plugins cannot share files. Fix mistakes in both.
#
# Reads and writes JSON. JSON::PP goes through a text letter by letter, which
# takes minutes for the hundreds of megabytes of a history; this takes seconds.
# Strings stay UTF-8 bytes in both directions.

use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(decode encode);

my %ESCAPED = (n => "\n", t => "\t", r => "\r", b => "\b", f => "\f");
my %ESCAPE = (reverse(%ESCAPED), '"' => '"', '\\' => '\\');

# Dies when the text is not JSON.
sub decode {
	my ($text) = @_;
	pos($text) = 0;
	my $value = value($text);
	$text =~ /\G\s*\z/gc or die "text after the value\n";
	return $value;
}

# These work on the caller's text ($_[0]), at its present position.
sub value {
	return string($_[0]) if $_[0] =~ /\G\s*"/gc;
	if ($_[0] =~ /\G\s*\{/gc) {
		my %object;
		return \%object if $_[0] =~ /\G\s*\}/gc;
		while (1) {
			$_[0] =~ /\G\s*"/gc or die "no key\n";
			my $key = string($_[0]);
			$_[0] =~ /\G\s*:/gc or die "no colon\n";
			$object{$key} = value($_[0]);
			next if $_[0] =~ /\G\s*,/gc;
			return \%object if $_[0] =~ /\G\s*\}/gc;
			die "an open object\n";
		}
	}
	if ($_[0] =~ /\G\s*\[/gc) {
		my @array;
		return \@array if $_[0] =~ /\G\s*\]/gc;
		while (1) {
			push @array, value($_[0]);
			next if $_[0] =~ /\G\s*,/gc;
			return \@array if $_[0] =~ /\G\s*\]/gc;
			die "an open array\n";
		}
	}
	return $1 + 0 if $_[0] =~ /\G\s*(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)/gc;
	return $1 eq 'true' ? 1 : $1 eq 'false' ? 0 : undef if $_[0] =~ /\G\s*(true|false|null)\b/gc;
	die "no value\n";
}

sub string {
	my $string = '';
	while (1) {
		$string .= $1 if $_[0] =~ /\G([^"\\]+)/gc;
		return $string if $_[0] =~ /\G"/gc;
		if ($_[0] =~ /\G\\u([dD][89abAB][0-9a-fA-F]{2})\\u([dD][c-fC-F][0-9a-fA-F]{2})/gc) {
			$string .= utf8_of(0x10000 + ((hex($1) & 0x3ff) << 10) + (hex($2) & 0x3ff));
		}
		elsif ($_[0] =~ /\G\\u([0-9a-fA-F]{4})/gc) {
			my $code = hex $1;
			$string .= utf8_of($code >= 0xd800 && $code < 0xe000 ? 0xfffd : $code);
		}
		elsif ($_[0] =~ /\G\\(["\\\/bfnrt])/gc) { $string .= $ESCAPED{$1} // $1 }
		else { die "an open string\n" }
	}
}

sub utf8_of {
	my $letter = chr $_[0];
	utf8::encode($letter);
	return $letter;
}

sub encode {
	my ($value) = @_;
	return 'null' if !defined $value;
	return '{' . join(",\n", map { encode("$_") . ':' . encode($value->{$_}) } sort keys %$value) . '}' if ref $value eq 'HASH';
	return '[' . join(',', map { encode($_) } @$value) . ']' if ref $value eq 'ARRAY';
	return $value if $value =~ /\A-?(?:0|[1-9]\d{0,14})(?:\.\d+)?\z/;
	(my $text = $value) =~ s/([\x00-\x1f"\\])/'\\' . ($ESCAPE{$1} \/\/ sprintf 'u%04x', ord $1)/ge;
	return "\"$text\"";
}

1;
