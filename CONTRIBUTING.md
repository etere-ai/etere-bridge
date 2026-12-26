# Contributing

The most useful thing you can do is try it with a real receiver and
[tell us how it went](https://github.com/etere-ai/etere-bridge/issues/new?template=test.yml).

With code:

- `swift test --scratch-path build.noindex` needs no receiver. Add a test that fails without your change.
- A new family of receivers is one more `ReceiverSource`. Say where its driver comes from and under which licence: it must
  be compatible with GPL-2.0-or-later.
- `ThirdParty` holds unmodified copies. Fix those libraries at their own home, then we take the new version.
- Every text of the window exists in Italian and English. A test checks it.

What will not be merged: letting a program on the network switch the antenna power on, accepting connections from outside
the private network, anything that transmits or calls home.
