# Testimage für deploy-kit v2: offizielles debian:13 plus Bordmittel aus Debian.
# Bauen/Starten über v2/tests/run-v2.sh (Image deploy-kit-v2-test:local).
FROM debian:13
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      bats jq sudo openssh-client shellcheck bsdutils util-linux procps passwd ca-certificates tar coreutils git curl \
 && rm -rf /var/lib/apt/lists/*
