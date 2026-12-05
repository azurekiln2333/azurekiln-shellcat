"""Minimal SSH server that emulates a PTY-backed shell.

Exists so client-side terminal bugs can be reproduced without a real host:
it logs every byte it receives, so a client that sends the wrong thing (or
hangs up at the wrong moment) is visible rather than guessed at.

Usage:
    python fake_sshd.py <port> <logfile>

Credentials: demo / demo
"""

import os
import socket
import sys
import threading

import paramiko

PORT = int(sys.argv[1])
LOG_PATH = sys.argv[2]

_log = open(LOG_PATH, "w", buffering=1)


def note(message):
    _log.write(message + "\n")
    _log.flush()


HOST_KEY_PATH = os.path.join(
    os.path.dirname(os.path.abspath(LOG_PATH)), "fake_sshd_host_key"
)
if not os.path.exists(HOST_KEY_PATH):
    paramiko.RSAKey.generate(2048).write_private_key_file(HOST_KEY_PATH)
HOST_KEY = paramiko.RSAKey(filename=HOST_KEY_PATH)

PROMPT = "demo@demo:~$ "


class Server(paramiko.ServerInterface):
    def check_auth_password(self, username, password):
        note("AUTH password user=%s" % username)
        if username == "demo" and password == "demo":
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def get_allowed_auths(self, username):
        return "password"

    def check_channel_request(self, kind, chanid):
        note("CHANNEL kind=%s" % kind)
        if kind == "session":
            return paramiko.OPEN_SUCCEEDED
        return paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    def check_channel_pty_request(
        self, channel, term, width, height, pixelwidth, pixelheight, modes
    ):
        note("PTY term=%s size=%sx%s" % (term, width, height))
        return True

    def check_channel_shell_request(self, channel):
        note("SHELL requested")
        return True

    def check_channel_exec_request(self, channel, command):
        note("EXEC %r" % command)
        return True

    def check_channel_env_request(self, channel, name, value):
        note("ENV %s=%s" % (name, value))
        return False


def pump(chan):
    """A bash-like read/echo loop over the channel."""
    note("SHELL started")
    chan.sendall("Welcome to the ShellCat test server\r\n")
    chan.sendall(PROMPT)

    buf = b""
    while True:
        try:
            data = chan.recv(4096)
        except Exception as error:  # noqa: BLE001 - report and stop
            note("recv error: %r" % error)
            break

        if not data:
            note("CLIENT sent EOF (closed stdin)")
            break

        note("RECV %r" % data)
        # A real PTY echoes what was typed.
        chan.sendall(data)
        buf += data

        while True:
            index = -1
            for i, ch in enumerate(buf):
                if ch in (0x0D, 0x0A):
                    index = i
                    break
            if index < 0:
                break

            line = buf[:index]
            rest = buf[index + 1 :]
            if rest[:1] == b"\n":
                rest = rest[1:]
            buf = rest

            text = line.decode("utf-8", "replace")
            note("LINE %r" % text)

            if text.strip() == "exit":
                chan.sendall("\r\nbye\r\n")
                note("closing channel (exit)")
                chan.close()
                note("SHELL ended")
                return

            chan.sendall("\r\nran: %s\r\n" % text)
            chan.sendall(PROMPT)

    try:
        chan.close()
    except Exception:  # noqa: BLE001
        pass
    note("SHELL ended")


def serve(client_sock):
    transport = paramiko.Transport(client_sock)
    transport.add_server_key(HOST_KEY)
    server = Server()
    try:
        transport.start_server(server=server)
    except Exception as error:  # noqa: BLE001
        note("handshake failed: %r" % error)
        return

    chan = transport.accept(20)
    if chan is None:
        note("no channel opened")
        return

    pump(chan)
    transport.close()


def main():
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", PORT))
    sock.listen(5)
    note("listening on 127.0.0.1:%d" % PORT)

    while True:
        client, _ = sock.accept()
        threading.Thread(target=serve, args=(client,), daemon=True).start()


if __name__ == "__main__":
    main()
