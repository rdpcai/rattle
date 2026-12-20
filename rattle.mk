# Build a standalone SDK: make -f rattle.mk [PREFIX=/path/to/sdk]
# Requires Git, GNU Make/coreutils, Bash, and rustup on x86-64 Linux with AVX2.
# Install rustup first if needed. The bootstrap installs the pinned toolchain and musl target.
# To package a completed bootstrap: make -f rattle.mk install-existing SOURCE=.
#
# PREFIX/bin contains rattle and antt. In an antt-project.json, mount "std"
# from PREFIX/share/antt/lib and "native" from PREFIX/share/antt/lib/native.
# For Rattle, pass the prebuilt crates explicitly (here with Bash):
#   crates=(core os access heap global alloc std)
#   libs=()
#   for c in "${crates[@]}"; do libs+=("$c=$PREFIX/lib/rattle/$c.rti"); done
#   "$PREFIX/bin/rattle" build --unproved --crate-name app --output app \
#     --library-crates core,os,access,heap,global,alloc,std "${libs[@]}" app=src/main.rt,core,std
# This SDK supplies the standalone build workflow. The Bazel proof workflow uses the source checkout.

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.ONESHELL:
.DEFAULT_GOAL := install

PREFIX ?= rattle-sdk
RATTLE_REPO ?= https://github.com/anthropics/rattle.git
RATTLE_REF ?= 3237c1496bb7566637d2bacf51c67d8c984d4e56
SOURCE ?= .
export PREFIX RATTLE_REPO RATTLE_REF SOURCE

.PHONY: install install-existing
install install-existing:
	@prefix=$$(realpath -ms -- "$$PREFIX")
	if [[ -e "$$prefix" || -L "$$prefix" ]]; then
		echo "Install destination already exists: $$prefix" >&2
		exit 1
	fi
	mkdir -p -- "$$(dirname -- "$$prefix")"
	work=$$(mktemp -d -- "$$(dirname -- "$$prefix")/.rattle-build.XXXXXXXX")
	trap 'rm -r -- "$$work"' EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	if [[ "$@" == install ]]; then
		export PATH="$$HOME/.cargo/bin:$$PATH"
		command -v rustup >/dev/null || { echo 'Install rustup before bootstrapping Rattle.' >&2; exit 1; }
		source_dir="$$work/source"
		git init -q "$$source_dir"
		git -C "$$source_dir" fetch --depth=1 "$$RATTLE_REPO" "$$RATTLE_REF"
		git -C "$$source_dir" checkout -q --detach FETCH_HEAD
		(cd "$$source_dir/antt" && rustup toolchain install --no-self-update --no-update \
			--target x86_64-unknown-linux-musl)
		"$$source_dir/rattle/bootstrap.sh"
	else
		source_dir=$$(realpath -e -- "$$SOURCE")
	fi

	sdk="$$work/sdk"
	build="$$source_dir/rattle/build"
	lib="$$sdk/lib/rattle"
	install -D "$$build/rattle" "$$sdk/bin/rattle"
	install -D "$$build/cargo/release/antt" "$$sdk/bin/antt"
	mkdir -p -- "$$lib" "$$sdk/share/antt" "$$sdk/share/rattle"
	cp -RL -- "$$source_dir/antt/lib" "$$sdk/share/antt/lib"
	install -m 644 "$$source_dir/antt/NOTICE.md" "$$sdk/share/antt/NOTICE.md"
	install -m 644 "$$source_dir/LICENSE" "$$source_dir/rattle/NOTICE" "$$sdk/share/rattle/"
	git -C "$$source_dir" rev-parse HEAD > "$$sdk/share/rattle/revision"

	lib_args=()
	for crate in core os access heap global alloc std; do
		stem="$$lib/$$crate"
		stage="$$build/stage5/$$crate"
		install -m 644 "$$stage.interface" "$$stem.rti"
		install -m 644 "$$stage.codegen-interface" "$$stem.rtc"
		install -m 644 "$$stage.bodies" "$$stem.rtb"
		install -m 644 "$$stage.object" "$$stem.rts"
		install -m 644 "$$build/stage2/$$crate.object" "$$stem.rto"
		"$$sdk/bin/rattle" export --crate-name "$$crate" --output "$$stem.rtg" "$$stem.rtb"
		lib_args+=("$$crate=$$stem.rti")
	done

	"$$sdk/bin/rattle" build --unproved --crate-name cat --output "$$work/cat" \
		--library-crates core,os,access,heap,global,alloc,std "$${lib_args[@]}" \
		"cat=$$source_dir/rattle/tests/programs/cat/src/main.rt,core,std"
	[[ $$(printf 'rattle smoke test\n' | "$$work/cat") == 'rattle smoke test' ]]
	"$$sdk/bin/antt" check --no-cache "$$sdk/share/antt/lib/src/Bool.antt"
	mv -T --no-clobber -- "$$sdk" "$$prefix"
	if [[ -d "$$sdk" ]]; then
		echo "Install destination appeared during build: $$prefix" >&2
		exit 1
	fi
	printf 'Installed Rattle and AnTT in %s\n' "$$prefix"
