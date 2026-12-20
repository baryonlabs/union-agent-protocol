"""Drive the guest's serial console: python3 serial.py [cmds-file]
Connects to 127.0.0.1:5555, logs everything to serial.log, waits for the IEx
prompt, then sends each line of the file and waits for the next prompt."""
import socket, sys, time, re
s = socket.create_connection(("127.0.0.1", 5555))
log = open("serial.log", "ab")
buf = b""
def read_until(pat, timeout):
    global buf
    end = time.time() + timeout
    s.settimeout(1)
    while time.time() < end:
        m = re.search(pat, buf)
        if m:
            out, buf = buf[:m.end()], buf[m.end():]
            return out
        try:
            d = s.recv(65536)
        except socket.timeout:
            continue
        if not d:
            break
        log.write(d); log.flush(); buf += d
    raise SystemExit("timeout waiting for %r; tail: %r" % (pat, buf[-500:]))
t0 = time.time()
if "--attach" in sys.argv:
    sys.argv.remove("--attach"); s.sendall(b"\r")
out = read_until(rb"iex\(\d+\)> ", 900)
print("prompt after %.1f s" % (time.time() - t0), flush=True)
for line in open(sys.argv[1]) if len(sys.argv) > 1 else []:
    line = line.rstrip("\n")
    if not line or line.startswith("#"): continue
    s.sendall(line.encode() + b"\r")
    out = read_until(rb"iex\(\d+\)> ", 900)
    print(out.decode(errors="replace"), flush=True)
