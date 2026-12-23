.PHONY: all dll panel clean

all: dll

dll:
	$(MAKE) -C proxy all

panel:
	python3 panel/server.py

clean:
	$(MAKE) -C proxy clean
