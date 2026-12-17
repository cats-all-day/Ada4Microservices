# Ada 2022 / SPARK (Gold) development environment using Alire (alr)
# Base: Ubuntu 24.04 LTS provides GLIBC 2.39, required by GNATprove 16.2.0's
# bundled Z3 prover (GLIBC_2.38+) alongside Alt-Ergo and CVC5.
FROM docker.io/library/ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    curl \
    git \
    libatomic1 \
    libgmp10 \
    make \
    pkg-config \
    python3 \
    unzip \
    xz-utils \
    && rm -rf /var/lib/apt/lists/*

ARG ALIRE_VERSION=2.1.0
RUN curl -fsSL \
      "https://github.com/alire-project/alire/releases/download/v${ALIRE_VERSION}/alr-${ALIRE_VERSION}-bin-x86_64-linux.zip" \
      -o /tmp/alire.zip \
    && unzip -q /tmp/alire.zip -d /tmp/alire \
    && install -m 0755 /tmp/alire/bin/alr /usr/local/bin/alr \
    && rm -rf /tmp/alire /tmp/alire.zip

ARG USER_NAME=spark
ARG USER_UID=1000
ARG USER_GID=1000

RUN (userdel -r ubuntu 2>/dev/null || true) \
    && (groupdel ubuntu 2>/dev/null || true) \
    && groupadd --gid "${USER_GID}" "${USER_NAME}" \
    && useradd --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/bash "${USER_NAME}" \
    && mkdir -p /workspace /opt/alire/settings /opt/alire/cache /opt/alire/share \
    && chown -R "${USER_UID}:${USER_GID}" /workspace /opt/alire

ENV ALIRE_SETTINGS_DIR=/opt/alire/settings \
    XDG_CACHE_HOME=/opt/alire/cache \
    XDG_DATA_HOME=/opt/alire/share

USER ${USER_NAME}
WORKDIR /workspace

# Configure Alire non-interactively, register the `alr gnatprove` alias,
# and install native FSF GNAT (Ada 2022) + GPRbuild.
RUN alr -n settings --global --set user.name "SPARK Developer" \
    && alr -n settings --global --set user.email "spark@example.com" \
    && alr -n settings --global --set user.github_login "spark-dev" \
    && alr -n settings --global --set alias.gnatprove "exec -P1 gnatprove" \
    && alr -n index --update-all \
    && alr -n toolchain --select gnat_native gprbuild

# Warm the global Alire cache with GNATprove and verify all bundled SMT provers
# (Alt-Ergo, CVC5, and Z3) execute cleanly without missing shared libraries.
RUN mkdir -p /tmp/spark_warmup \
    && cd /tmp/spark_warmup \
    && alr -n init --bin spark_warmup \
    && cd /tmp/spark_warmup/spark_warmup \
    && alr -n with gnatprove \
    && alr -n build -- -gnatwae -gnatyg -gnat2022 \
    && alr -n exec -- gnatprove --version | tee /tmp/gnatprove_version.txt \
    && ! grep -qi "not found" /tmp/gnatprove_version.txt \
    && rm -rf /tmp/spark_warmup /tmp/gnatprove_version.txt

CMD ["bash"]
