#!/usr/bin/env python3
"""Create a local BIN wallet and print its public mining address."""
import base64
import fcntl
import getpass
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import subprocess
import sys
import tempfile
import time


def rpc(port, context, auth, method, *params):
    connection = http.client.HTTPSConnection("127.0.0.1", port, timeout=5, context=context)
    try:
        connection.request(
            "POST",
            "/",
            json.dumps({"jsonrpc": "1.0", "id": 1, "method": method, "params": params}),
            {"Authorization": "Basic " + auth, "Content-Type": "application/json"},
        )
        reply = connection.getresponse()
        if reply.status != 200:
            raise RuntimeError(f"Wallet RPC {method} returned HTTP {reply.status}.")
        payload = json.loads(reply.read())
        if payload["error"]:
            raise RuntimeError(f"Wallet RPC {method} failed: {payload['error']['message']}")
        return payload["result"]
    finally:
        connection.close()


def create_address(executable, directory, passphrase):
    with socket.socket() as reserved:
        reserved.bind(("127.0.0.1", 0))
        port = reserved.getsockname()[1]
    password = secrets.token_urlsafe(32)
    config = directory / "binwallet.conf"
    config.write_text(
        f"rpclisten=127.0.0.1:{port}\nusername=local-wallet\npassword={password}\n"
        "usespv=1\nconnect=127.0.0.1:1\n"
    )
    args = [executable, f"--appdata={directory}", f"--configfile={config}"]
    created = subprocess.run(
        [*args, "--createfromfile=/proc/self/fd/0"],
        input=json.dumps({"PrivatePassphrase": passphrase}),
        capture_output=True,
        text=True,
        timeout=90,
    )
    if created.returncode != 0:
        raise RuntimeError("binwallet could not create the wallet. Check the release and host requirements.")
    phrase = created.stdout.strip().splitlines()[-1]
    if len(phrase.split()) != 12:
        raise RuntimeError("binwallet did not return a 12-word recovery phrase.")
    (directory / "recovery-phrase.txt").write_text(phrase + "\n")

    cert = directory / "rpc.cert"
    key = directory / "rpc.key"
    auth = base64.b64encode(f"local-wallet:{password}".encode()).decode()
    with subprocess.Popen(
        [*args, f"--rpccert={cert}", f"--rpckey={key}"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    ) as daemon:
        try:
            deadline = time.monotonic() + 45
            while True:
                try:
                    context = ssl.create_default_context(cafile=str(cert))
                    rpc(port, context, auth, "walletislocked")
                    break
                except (OSError, http.client.HTTPException, RuntimeError):
                    if daemon.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("The local wallet RPC did not start.")
                    time.sleep(0.25)
            rpc(port, context, auth, "walletpassphrase", passphrase, 60)
            address = rpc(port, context, auth, "getnewaddress")
            owned = rpc(port, context, auth, "validateaddress", address)
            if not (address.startswith(("bin1p", "bin1z")) and owned["ismine"]):
                raise RuntimeError("binwallet could not verify ownership of the mainnet address.")
            rpc(port, context, auth, "walletlock")
        finally:
            if daemon.poll() is None:
                daemon.terminate()
                try:
                    daemon.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    daemon.kill()
                    daemon.wait()

    config.unlink()
    cert.unlink()
    key.unlink()
    (directory / "address.txt").write_text(address + "\n")
    return address


def choose_passphrase(save_to=None):
    descriptor = os.environ.get("BIN_WALLET_PASSPHRASE_FD")
    if descriptor is not None:
        with os.fdopen(int(descriptor)) as source:
            passphrase = source.readline().rstrip("\n")
    else:
        try:
            tty = open("/dev/tty", "r+") if sys.stdin.isatty() else None
        except OSError:
            tty = None
        if tty is None:
            # No terminal (an agent, CI or a script): generate a strong passphrase
            # and keep it next to the wallet, readable only by you.
            passphrase = secrets.token_urlsafe(32)
            if save_to is not None:
                (save_to / "passphrase.txt").write_text(passphrase + "\n")
            print("No terminal found: generated a wallet passphrase and saved it to passphrase.txt "
                  "in the wallet directory (mode 0600). It sits beside the wallet, so move it offline "
                  "with your recovery phrase.", file=sys.stderr)
        else:
            with tty:
                passphrase = getpass.getpass("New BIN wallet passphrase: ")
                if passphrase != getpass.getpass("Repeat the passphrase: "):
                    raise RuntimeError("The passphrases differ.")
    if len(passphrase.strip()) < 12:
        raise RuntimeError("Choose a passphrase of at least 12 characters.")
    return passphrase


def main():
    os.umask(0o077)
    root = Path(sys.argv[2]).expanduser().resolve()
    root.mkdir(parents=True, exist_ok=True)
    if root.stat().st_uid != os.getuid() or root.stat().st_mode & 0o077:
        raise RuntimeError(f"Use a wallet directory owned by you with mode 0700. Got {root}.")
    wallet = root / "wallet"
    with (root / ".wallet.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if wallet.exists():
            address = (wallet / "address.txt").read_text().strip()
            if not address.startswith(("bin1p", "bin1z")) or not (wallet / "mainnet/wallet.db").is_file():
                raise RuntimeError(f"Wallet files are incomplete in {wallet}.")
        else:
            with tempfile.TemporaryDirectory(prefix="create-", dir=root) as temp:
                staged = Path(temp) / "wallet"
                staged.mkdir()
                address = create_address(sys.argv[1], staged, choose_passphrase(staged))
                staged.rename(wallet)
    print(address)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
