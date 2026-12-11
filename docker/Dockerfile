# Reproducible build container for sm-x700-linux-pmos
# Includes the aarch64 cross-toolchain, kernel build deps, device-tree-compiler,
# mkbootimg, sparse image utils, firmware extraction tools, and pmbootstrap 3.x.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        android-sdk-libsparse-utils \
        bc \
        binutils-aarch64-linux-gnu \
        bison \
        build-essential \
        ca-certificates \
        cpio \
        curl \
        device-tree-compiler \
        file \
        flex \
        gcc-aarch64-linux-gnu \
        git \
        gzip \
        heimdall-flash \
        kmod \
        libelf-dev \
        libssl-dev \
        lz4 \
        make \
        mkbootimg \
        mtools \
        openssh-client \
        patch \
        perl \
        python3 \
        python3-pip \
        python3-venv \
        rsync \
        tar \
        usbutils \
        zstd \
    && rm -rf /var/lib/apt/lists/*

# Work around Ubuntu 24.04 mkbootimg packaging bug (missing gki.generate_gki_certificate
# module; only used with --gki_signing_key, which we do not use) and verify mkbootimg runs.
RUN if ! mkbootimg --help >/dev/null 2>&1; then \
        mkdir -p /usr/lib/python3/dist-packages/gki \
        && touch /usr/lib/python3/dist-packages/gki/__init__.py \
        && printf 'def generate_gki_certificate(*args, **kwargs):\n    raise RuntimeError("GKI signing is not supported by Ubuntu 24.04 mkbootimg package")\n' \
            > /usr/lib/python3/dist-packages/gki/generate_gki_certificate.py \
        && mkbootimg --help >/dev/null; \
    fi

# Install pmbootstrap 3.x (Ubuntu 24.04's apt package is 2.x, too old for current pmaports).
RUN python3 -m venv /opt/pmbootstrap-venv \
    && /opt/pmbootstrap-venv/bin/pip install --no-cache-dir \
        "git+https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git" \
    && ln -s /opt/pmbootstrap-venv/bin/pmbootstrap /usr/local/bin/pmbootstrap

# Allow git to operate smoothly when the container runs with arbitrary host UID:GID
RUN git config --system --add safe.directory '*'

WORKDIR /workspace
