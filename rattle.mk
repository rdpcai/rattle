# From a clone, run make -f rattle.mk [PREFIX=/path/to/sdk].
# Requires Git, GNU Make/coreutils, Bash, curl, GCC/G++, and rustup on x86-64 Linux with AVX2.
# The default bootstraps HEAD and runs both upstream Bazel test commands in a disposable checkout.
# Use a filesystem with room for the upstream test suite (see rattle/README.md).
# BAZEL_JOBS controls test/build parallelism. Set BAZEL to an executable path to use your own Bazel.
# To reuse a completed bootstrap and still run all tests: make -f rattle.mk install-existing
#
# PREFIX/bin contains rattle and antt. In an antt-project.json, mount "std"
# from PREFIX/share/antt/lib and "native" from PREFIX/share/antt/lib/native.
# For Rattle, pass the prebuilt crates explicitly (here with Bash):
#   crates=(core os access heap global alloc std)
#   libs=()
#   for c in "${crates[@]}"; do libs+=("$c=$PREFIX/lib/rattle/$c.rti"); done
#   "$PREFIX/bin/rattle" build --unproved --crate-name app --output app \
#     --library-crates core,os,access,heap,global,alloc,std "${libs[@]}" app=src/main.rt,core,std
# For verified builds, run the SDK's Bazel from the rattle/ source directory.
# The default install prepares rattle/build/rattle for those Bazel rules.

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.ONESHELL:
.DEFAULT_GOAL := install

PREFIX ?= rattle/build/sdk
SOURCE ?= .
BAZEL ?=
BAZEL_JOBS ?= 4
export PREFIX SOURCE BAZEL BAZEL_JOBS

.PHONY: install install-existing
install install-existing:
	@prefix=$$(realpath -ms -- "$$PREFIX")
	checkout=$$(git -C "$$SOURCE" rev-parse --show-toplevel)
	revision=$$(git -C "$$checkout" rev-parse HEAD)
	if [[ -e "$$prefix" || -L "$$prefix" ]]; then
		echo "Install destination already exists: $$prefix" >&2
		exit 1
	fi
	mkdir -p -- "$$(dirname -- "$$prefix")"
	work=$$(mktemp -d -- "$$(dirname -- "$$prefix")/.rattle-build.XXXXXXXX")
	cleanup() {
		# Bazel marks test-output directories read-only.
		find "$$work" -type d ! -perm -u+w -exec chmod u+w {} +
		rm -rf -- "$$work"
	}
	trap cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	export PATH="$$HOME/.cargo/bin:$$PATH"
	for tool in gcc g++; do
		command -v "$$tool" >/dev/null || { echo "Install $$tool to run Rattle's Bazel tests." >&2; exit 1; }
	done
	if [[ "$@" == install ]]; then
		command -v rustup >/dev/null || { echo 'Install rustup before bootstrapping Rattle.' >&2; exit 1; }
		build="$$work/source/rattle/build"
	else
		build="$$checkout/rattle/build"
	fi
	source_dir="$$work/source"
	mkdir -- "$$source_dir"
	git -C "$$checkout" archive "$$revision" | tar -x -C "$$source_dir"
	sdk="$$work/sdk"
	mkdir -p -- "$$sdk/bin"
	if [[ -n "$$BAZEL" ]]; then
		bazel=$$(realpath -e -- "$$(command -v "$$BAZEL")")
	else
		version=$$(cat "$$source_dir/rattle/.bazelversion")
		binary="bazel-$$version-linux-x86_64"
		url="https://releases.bazel.build/$$version/release/$$binary"
		curl -fsSL --retry 3 "$$url" -o "$$work/$$binary"
		curl -fsSL --retry 3 "$$url.sha256" -o "$$work/$$binary.sha256"
		(cd "$$work" && sha256sum -c "$$binary.sha256")
		install "$$work/$$binary" "$$sdk/bin/bazel"
		bazel="$$sdk/bin/bazel"
	fi
	if [[ "$@" == install ]]; then
		(cd "$$source_dir/antt" && rustup toolchain install --no-self-update --no-update \
			--target x86_64-unknown-linux-musl)
		"$$source_dir/rattle/bootstrap.sh"
	else
		install -D "$$build/rattle" "$$source_dir/rattle/build/rattle"
	fi

	(
		cd "$$source_dir/rattle"
		opts=(--batch --output_user_root="$$work/bazel")
		test_opts=(--jobs="$$BAZEL_JOBS" --spawn_strategy=linux-sandbox --strategy=TestRunner=linux-sandbox)
		"$$bazel" "$${opts[@]}" test "$${test_opts[@]}" --define checked=off //...
		"$$bazel" "$${opts[@]}" test "$${test_opts[@]}" //compiler:proved //compiler:verdicts
	)
	echo 'Repository tests passed. Packaging the SDK.'
	lib="$$sdk/lib/rattle"
	install -D "$$build/rattle" "$$sdk/bin/rattle"
	install -D "$$build/cargo/release/antt" "$$sdk/bin/antt"
	mkdir -p -- "$$lib" "$$sdk/share/antt" "$$sdk/share/rattle"
	cp -RL -- "$$source_dir/antt/lib" "$$sdk/share/antt/lib"
	install -m 644 "$$source_dir/antt/NOTICE.md" "$$sdk/share/antt/NOTICE.md"
	install -m 644 "$$source_dir/LICENSE" "$$source_dir/rattle/NOTICE" "$$sdk/share/rattle/"
	printf '%s\n' "$$revision" > "$$sdk/share/rattle/revision"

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

	for level in dev --baseline -O3; do
		level_args=()
		if [[ "$$level" != dev ]]; then
			level_args=("$$level")
		fi
		"$$sdk/bin/rattle" build --unproved "$${level_args[@]}" --crate-name cat --output "$$work/cat" \
			--library-crates core,os,access,heap,global,alloc,std "$${lib_args[@]}" \
			"cat=$$source_dir/rattle/tests/programs/cat/src/main.rt,core,std"
		[[ $$(printf 'rattle smoke test\n' | "$$work/cat") == 'rattle smoke test' ]]
	done
	"$$sdk/bin/antt" check --no-cache "$$sdk/share/antt/lib/native/src/Nat.antt"
	mv -T --no-clobber -- "$$sdk" "$$prefix"
	if [[ -d "$$sdk" ]]; then
		echo "Install destination appeared during build: $$prefix" >&2
		exit 1
	fi
	compiler="$$checkout/rattle/build/rattle"
	if [[ ! -e "$$compiler" && ! -L "$$compiler" ]]; then
		mkdir -p -- "$$(dirname -- "$$compiler")"
		ln -srT -- "$$prefix/bin/rattle" "$$compiler"
	fi
	printf 'Installed Rattle and AnTT in %s\n' "$$prefix"
