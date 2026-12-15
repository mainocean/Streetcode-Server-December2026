# syntax=docker/dockerfile:1
# Streetcode API — multi-stage build, non-root runtime.
# .NET 6 is EOL since 2024-11-12; the version bump is tracked in HC-07.
ARG DOTNET_VERSION=6.0

# ---- build: restore (cached layer) -> publish Release ----
FROM mcr.microsoft.com/dotnet/sdk:${DOTNET_VERSION} AS build
WORKDIR /src

# Only the project files first, so `dotnet restore` is cached
# until a dependency changes.
COPY Streetcode/settings.ruleset ./
COPY Streetcode/Streetcode.WebApi/Streetcode.WebApi.csproj Streetcode.WebApi/
COPY Streetcode/Streetcode.BLL/Streetcode.BLL.csproj Streetcode.BLL/
COPY Streetcode/Streetcode.DAL/Streetcode.DAL.csproj Streetcode.DAL/
RUN dotnet restore Streetcode.WebApi/Streetcode.WebApi.csproj

COPY Streetcode/ ./
RUN dotnet publish Streetcode.WebApi/Streetcode.WebApi.csproj \
      --configuration Release --no-restore \
      --output /app/publish /p:UseAppHost=false

# ---- runtime: ASP.NET only, no SDK, no curl/gpg ----
FROM mcr.microsoft.com/dotnet/aspnet:${DOTNET_VERSION} AS runtime

# .NET 6 is EOL and its images are no longer rebuilt, so Debian security
# fixes (e.g. libgnutls30, CVE-2026-33845) come in here; Trivy fails otherwise.
# Debian 11 has moved to archive.debian.org: deb.debian.org still serves the
# indexes but 404s on the packages. Archived Release files expire, so the
# date check is off; apt still verifies the archive signatures.
RUN rm -f /etc/apt/sources.list.d/* \
 && printf '%s\n' \
      'deb https://archive.debian.org/debian bullseye main' \
      'deb https://archive.debian.org/debian-security bullseye-security main' \
      > /etc/apt/sources.list \
 && apt-get -o Acquire::Check-Valid-Until=false update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/*

# .NET 6 images have no built-in non-root user, so create one.
RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home \
      --shell /usr/sbin/nologin app \
 && mkdir -p /app/data/blobs \
 && chown -R app:app /app/data

WORKDIR /app
# App files stay owned by root: the process can read them, not modify them.
COPY --from=build /app/publish ./

# Non-root cannot bind :80, so listen on 8080.
# Blob storage moves from ../../BlobStorageFolder/ (= /) to a writable dir.
ENV ASPNETCORE_URLS=http://+:8080 \
    STREETCODE_Blob__BlobStorePath=/app/data/blobs/

USER 10001:10001
EXPOSE 8080
ENTRYPOINT ["dotnet", "Streetcode.WebApi.dll"]
