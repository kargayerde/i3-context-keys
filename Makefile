PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
MANDIR ?= $(PREFIX)/share/man
DOCDIR ?= $(PREFIX)/share/doc/i3-context-keys

.PHONY: help install uninstall test

help:
	@echo "make install    install to $(PREFIX) (change it with PREFIX=...)"
	@echo "make uninstall  remove it again"
	@echo "make test       run the tests"

install:
	install -Dm755 i3-context-keys.sh "$(DESTDIR)$(BINDIR)/i3-context-keys"
	install -Dm644 i3-context-keys.1 "$(DESTDIR)$(MANDIR)/man1/i3-context-keys.1"
	install -Dm644 example.conf "$(DESTDIR)$(DOCDIR)/example.conf"

uninstall:
	rm -f "$(DESTDIR)$(BINDIR)/i3-context-keys"
	rm -f "$(DESTDIR)$(MANDIR)/man1/i3-context-keys.1"
	rm -f "$(DESTDIR)$(DOCDIR)/example.conf"
	-rmdir "$(DESTDIR)$(DOCDIR)" 2>/dev/null

test:
	bash tests/context-keys.test.sh
	bash tests/tmux.test.sh
	bash tests/keys.test.sh
	bash tests/apps.test.sh
