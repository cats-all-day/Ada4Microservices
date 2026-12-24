# Build AWS-LC (v5.19.0), s2n-tls (v1.7.17), and the minimal client-only C shim
# (libada4m_tls.a) into tls_client/build/install.

ROOT_DIR       := $(abspath ..)
THIRD_PARTY    := $(ROOT_DIR)/third_party
AWS_LC_SRC     := $(THIRD_PARTY)/aws-lc
S2N_SRC        := $(THIRD_PARTY)/s2n-tls

BUILD_DIR      := $(abspath build)
INSTALL_DIR    := $(BUILD_DIR)/install
SHIM_BUILD     := $(BUILD_DIR)/shim

# Stage CMake trees on a native POSIX filesystem by default so builds work
# cleanly both on native Linux and inside Windows/WSL container bind mounts.
CMAKE_WORK_DIR ?= /tmp/ada4m_tls_cmake
STAGE_INSTALL  := $(CMAKE_WORK_DIR)/install
AWS_LC_BUILD   := $(CMAKE_WORK_DIR)/aws-lc
S2N_BUILD      := $(CMAKE_WORK_DIR)/s2n-tls

CMAKE          ?= cmake
CC             ?= cc
AR             ?= ar
JOBS           ?= $(shell nproc 2>/dev/null || echo 4)

CMAKE_GEN      ?= $(shell command -v ninja >/dev/null 2>&1 && echo -GNinja || echo)

LIBCRYPTO      := $(INSTALL_DIR)/lib/libcrypto.a
LIBS2N         := $(INSTALL_DIR)/lib/libs2n.a
LIBSHIM        := $(INSTALL_DIR)/lib/libada4m_tls.a

.PHONY: all aws-lc s2n-tls shim clean

all: $(LIBSHIM)

aws-lc: $(LIBCRYPTO)

s2n-tls: $(LIBS2N)

shim: $(LIBSHIM)

$(LIBCRYPTO):
	@if [ ! -f "$(AWS_LC_SRC)/CMakeLists.txt" ]; then \
		echo "ERROR: third_party/aws-lc submodule is not initialized." >&2; \
		echo "Run: git submodule update --init --recursive" >&2; \
		exit 1; \
	fi
	mkdir -p "$(CMAKE_WORK_DIR)" "$(INSTALL_DIR)/lib" "$(INSTALL_DIR)/include"
	$(CMAKE) -S "$(AWS_LC_SRC)" -B "$(AWS_LC_BUILD)" $(CMAKE_GEN) \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$(STAGE_INSTALL)" \
		-DCMAKE_INSTALL_LIBDIR=lib \
		-DBUILD_SHARED_LIBS=OFF \
		-DBUILD_TESTING=OFF \
		-DBUILD_LIBSSL=OFF \
		-DBUILD_TOOL=OFF \
		-DDISABLE_GO=ON \
		-DDISABLE_PERL=ON \
		-DENABLE_SOURCE_MODIFICATION=OFF
	$(CMAKE) --build "$(AWS_LC_BUILD)" --parallel $(JOBS)
	$(CMAKE) --install "$(AWS_LC_BUILD)"
	cp "$(STAGE_INSTALL)/lib/libcrypto.a" "$(LIBCRYPTO)"
	cp -r "$(STAGE_INSTALL)/include/." "$(INSTALL_DIR)/include/"

$(LIBS2N): $(LIBCRYPTO)
	@if [ ! -f "$(S2N_SRC)/CMakeLists.txt" ]; then \
		echo "ERROR: third_party/s2n-tls submodule is not initialized." >&2; \
		echo "Run: git submodule update --init --recursive" >&2; \
		exit 1; \
	fi
	$(CMAKE) -S "$(S2N_SRC)" -B "$(S2N_BUILD)" $(CMAKE_GEN) \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_PREFIX_PATH="$(STAGE_INSTALL)" \
		-DCMAKE_INSTALL_PREFIX="$(STAGE_INSTALL)" \
		-DCMAKE_INSTALL_LIBDIR=lib \
		-DBUILD_SHARED_LIBS=OFF \
		-DBUILD_TESTING=OFF \
		-DS2N_INSTALL_S2NC_S2ND=OFF
	$(CMAKE) --build "$(S2N_BUILD)" --parallel $(JOBS)
	$(CMAKE) --install "$(S2N_BUILD)"
	cp "$(STAGE_INSTALL)/lib/libs2n.a" "$(LIBS2N)"
	cp -r "$(STAGE_INSTALL)/include/." "$(INSTALL_DIR)/include/"

$(LIBSHIM): $(LIBS2N) c_shim/ada4m_tls.h c_shim/ada4m_tls.c
	mkdir -p "$(SHIM_BUILD)" "$(INSTALL_DIR)/lib"
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wpedantic \
		-I"$(INSTALL_DIR)/include" \
		-I"c_shim" \
		-c c_shim/ada4m_tls.c \
		-o "$(SHIM_BUILD)/ada4m_tls.o"
	$(AR) rcs "$(LIBSHIM)" "$(SHIM_BUILD)/ada4m_tls.o"

clean:
	rm -rf "$(BUILD_DIR)" "$(CMAKE_WORK_DIR)"
