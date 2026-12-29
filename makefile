# makefile
TARGET = poltergeist-mcp
MAIN = src/poltergeist/mcp/main.cr
VERSION = $(shell shards version)
SOURCES = $(shell find src -name '*.cr')

# Install layout relative to the prefix; packager installs bin/ and share/ as staged.
BIN_PATH = bin/$(TARGET)
DOC_PATH = share/doc/poltergeist

# Static builds run in Alpine (musl). The parent folder is mounted at its own path so
# shard.override.yml path dependencies (lib/ symlinks to ../libs) resolve inside.
CONTAINER ?= podman
ALPINE_IMAGE = docker.io/crystallang/crystal:latest-alpine
ALPINE_PACKAGES = make git wayland-dev wayland-static libxkbcommon-dev libxkbcommon-static libffi-dev
# Rootless podman maps container root to the caller; docker leaves root-owned files.
CONTAINER_CHOWN = $(if $(filter docker,$(notdir $(CONTAINER))), && chown -R $(shell id -u):$(shell id -g) bin share lib)

.PHONY: all help build stage stage-static clean

all: build

help:               ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36mmake %-12s\033[0m \033[2;37m%s\033[0m\n", $$1, $$2}'

$(TARGET): $(SOURCES)
	{ shards check >/dev/null 2>&1 || shards install; }
	crystal build $(MAIN) --release --no-debug -o $@

build: $(TARGET)    ## Build poltergeist-mcp when its sources changed

stage:              ## Lay out the install tree in bin/ and share/ for packager (STATIC=1 links statically)
	@[ -z "$$PACKAGER_VERSION" ] || [ "$$PACKAGER_VERSION" = "$(VERSION)" ] || \
		{ echo "packager.json version $$PACKAGER_VERSION does not match shard.yml $(VERSION)" >&2; exit 1; }
	{ shards check >/dev/null 2>&1 || shards install; }
	rm -rf bin share
	mkdir -p bin
	crystal build $(MAIN) --release --no-debug $(if $(STATIC),--static) -o $(BIN_PATH)
	strip $(BIN_PATH)
	install -D -m 644 LICENSE $(DOC_PATH)/LICENSE
	install -m 644 README.md THIRD_PARTY_NOTICES $(DOC_PATH)
	install -D -m 644 -t $(DOC_PATH)/guides guides/*.md

stage-static:       ## Run stage with a static binary in an Alpine container (CONTAINER=podman|docker)
	$(CONTAINER) run --rm --security-opt label=disable -v "$(abspath ..):$(abspath ..)" -w "$(CURDIR)" \
		-e PACKAGER_VERSION $(ALPINE_IMAGE) \
		sh -euc 'apk add --no-cache $(ALPINE_PACKAGES) && make stage STATIC=1$(CONTAINER_CHOWN)'

clean:              ## Remove the built binary, the packager staging tree and dist/
	rm -rf $(TARGET) bin share dist
