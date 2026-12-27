# Contributing

The most useful thing you can do is try it with a real receiver or a real radio, and
[tell us how it went](https://github.com/etere-ai/etere-bridge/issues/new?template=test.yml).

With code:

- `swift test -c release -Xswiftc -enable-testing --no-parallel --scratch-path build.noindex` needs no receiver and no radio, only `scripts/build-hamlib.sh` before it. Add a test that fails without your change.
- A new family of receivers is one more `ReceiverSource`. Say where its driver comes from and under which licence: it must
  be compatible with GPL-2.0-or-later.
- `ThirdParty` holds unmodified copies. Fix those libraries at their own home, then we take the new version.
- Every text of the window exists in Italian and English. A test checks it.

What will not be merged: letting a program on the network switch the antenna power on, accepting connections from outside
the private network, letting the network key a radio without the person at the Mac saying so, anything that calls home by itself.
