#!/usr/bin/perl
# Eave native messaging host.
#
# Chrome spawns this script when the Eave Subtitles extension opens its
# native messaging port, and speaks a 4-byte little-endian length-prefixed
# JSON protocol on stdin/stdout. This host has no logic of its own: it
# forwards every subtitle frame Chrome sends to the Unix socket Eave listens
# on, and pipes Eave's status replies back in the other direction, framed.
#
# Usage (Chrome invokes it exactly like this; do not add parameters):
#   eave-native-host.pl <chrome-extension://origin>

use strict;
use warnings;

use IO::Socket::UNIX;
use IO::Select;

binmode STDIN;
binmode STDOUT;
$| = 1;

my $socket_path = $ENV{EAVE_SUBTITLE_SOCKET}
    || "$ENV{HOME}/Library/Application Support/Eave/chrome-subtitles.sock";

my $sock;

sub connect_to_eave {
    return $sock if $sock;
    $sock = IO::Socket::UNIX->new(
        Peer => $socket_path,
        Type => SOCK_STREAM(),
        Timeout => 1,
    );
    return unless $sock;
    binmode $sock;
    return $sock;
}

sub drop_socket {
    return unless $sock;
    close($sock);
    undef $sock;
}

sub send_native_frame {
    my ($payload) = @_;
    defined syswrite(STDOUT, pack('V', length($payload)) . $payload) or exit 0;
}

sub read_exact {
    my ($length) = @_;
    my $data = '';
    while (length($data) < $length) {
        my $chunk;
        my $read = sysread(STDIN, $chunk, $length - length($data));
        return undef unless defined $read && $read > 0;
        $data .= $chunk;
    }
    return $data;
}

sub read_native_frame {
    my $header = read_exact(4);
    return undef unless defined $header;
    my $length = unpack('V', $header);
    return '' if $length == 0;
    return read_exact($length);
}

while (1) {
    connect_to_eave();

    my $select = IO::Select->new();
    $select->add(\*STDIN);
    $select->add($sock) if $sock;

    # A one second tick doubles as the retry cadence while Eave is not running.
    my @ready = $select->can_read(1.0);
    for my $handle (@ready) {
        if ($handle == \*STDIN) {
            my $payload = read_native_frame();
            # Chrome closes stdin when the port dies; that ends this host.
            exit 0 unless defined $payload;

            if ($sock) {
                # The socket carries the same length-prefixed framing native
                # messaging uses -- Eave's server parses frames, not bare
                # JSON, so the header stripped on read goes back on here.
                defined syswrite($sock, pack('V', length($payload)) . $payload)
                    or drop_socket();
            }
            # With no socket there is nothing to forward; tell the extension
            # Eave is not reachable so its badge reflects reality.
            send_native_frame('{"type":"status","connected":false}') unless $sock;
        }
        elsif ($sock && $handle == $sock) {
            my $data;
            my $read = sysread($sock, $data, 65536);
            if (!defined $read || $read == 0) {
                drop_socket();
                next;
            }
            # Eave only writes single small status lines, so one read is one
            # message; framing it directly keeps the host stateless.
            send_native_frame($data);
        }
    }
}
