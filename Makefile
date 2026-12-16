.PHONY: all clean

SWIFTC ?= swiftc
FLAGS ?= -O

BIN := build
SRC := capture player tools

all: $(BIN)/miccap $(BIN)/micplay $(BIN)/miccheck

$(BIN):
	mkdir -p $(BIN)

$(BIN)/miccap: capture/miccap.swift | $(BIN)
	$(SWIFTC) $(FLAGS) $< -o $@

$(BIN)/micplay: player/micplay.swift | $(BIN)
	$(SWIFTC) $(FLAGS) $< -o $@

$(BIN)/miccheck: tools/miccheck.swift | $(BIN)
	$(SWIFTC) $(FLAGS) $< -o $@

clean:
	rm -rf $(BIN)
