#!/usr/bin/env bash
# -*- coding: utf-8 -*-
#
# This file is part of the wrf-installer distribution (https://github.com/i4sea/wrf-installer).
# Copyright (c) 2026 i4sea.
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, version 3.
#
# This program is distributed in the hope that it will be useful, but
# WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
# General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program. If not, see <http://www.gnu.org/licenses/>.
#
# WRF 4.4.2 + WPS 4.4 tuned for AMD Milan (GCP c2d). Same library versions
# and MPICH 4.1.1 as 4.4.2-gcc-mpich-x86.sh; differences:
#   - gcc/gfortran 11.5 (ubuntu-toolchain-r PPA), the compiler of the first
#     Milan build (focal's own gcc-10 also accepts -march=znver3);
#   - WRF compiled with -O3 -funroll-loops -ftree-vectorize -march=znver3;
#   - WPS keeps the default -O and no -march, because it runs on the
#     cluster's Intel login node. geogrid/metgrid still link WRF's I/O
#     libraries, so they carry some znver3 (AVX2) code; the login runs it,
#     and the build has no AVX-512 or AMD-only instructions.
# Installs under /shared, the path the cluster mounts, and packs
# /shared/{library,wrf,wps} into $OUTPUT_TARBALL.
#
# shellcheck disable=SC2164

set -eo pipefail;

BASE_INSTALL_DIR=/shared;
WRF_INSTALL_DIR=$BASE_INSTALL_DIR/wrf;
WPS_INSTALL_DIR=$BASE_INSTALL_DIR/wps;
LIB_INSTALL_DIR=$BASE_INSTALL_DIR/library;
OUTPUT_TARBALL=${OUTPUT_TARBALL:-$HOME/wrf-wps-binary-ubuntu-focal-gcp-znver3-milan-mpich4.tar.gz};
JOBS=${JOBS:-$(nproc)};

WRF_FCOPTIM="-O3 -funroll-loops -ftree-vectorize -march=znver3 -fallow-argument-mismatch -fallow-invalid-boz";

TMP_BUILD_DIR=$(mktemp -d -t wrf-XXXXXXXXXX);
TMP_DOWNLOAD_DIR=$TMP_BUILD_DIR/downloads;

export CC=gcc;
export CXX=g++;
export FC=gfortran;
export F77=gfortran;

export LD_LIBRARY_PATH=$LIB_INSTALL_DIR/lib:$LD_LIBRARY_PATH;
export CPPFLAGS=-I$LIB_INSTALL_DIR/include;
export LDFLAGS=-L$LIB_INSTALL_DIR/lib;
export PATH=$LIB_INSTALL_DIR/bin:$PATH;


enter_temporary_download_folder() {
    mkdir -p "$TMP_DOWNLOAD_DIR";
    cd "$TMP_DOWNLOAD_DIR";
}

install_base_dependencies() {
    export DEBIAN_FRONTEND=noninteractive;

    sudo apt update;
    sudo apt install -y --no-install-recommends software-properties-common gpg-agent;
    sudo add-apt-repository -y ppa:ubuntu-toolchain-r/test;
    sudo apt update;
    sudo apt install -y --no-install-recommends \
        gcc-11 gfortran-11 g++-11 libtool automake autoconf build-essential \
        curl make m4 csh libc6-dev unzip libjpeg-dev;

    # WRF and WPS configure look for plain gcc/gfortran.
    sudo update-alternatives --install /usr/bin/gcc gcc /usr/bin/gcc-11 110 \
        --slave /usr/bin/g++ g++ /usr/bin/g++-11 \
        --slave /usr/bin/gfortran gfortran /usr/bin/gfortran-11;
    gcc --version | head -1;
    gfortran --version | head -1;

    sudo mkdir -p $BASE_INSTALL_DIR;
    sudo chown "$(id -u):$(id -g)" $BASE_INSTALL_DIR;
}

install_zlib() {
    enter_temporary_download_folder;

    curl -fL -O "https://zlib.net/fossils/zlib-1.2.13.tar.gz";
    tar -xzf zlib-1.2.13.tar.gz;
    cd zlib-1.2.13;

    ./configure --prefix=$LIB_INSTALL_DIR;
    make -j "$JOBS";
    make install;
}

install_hdf5() {
    enter_temporary_download_folder;

    curl -fL -O "https://support.hdfgroup.org/ftp/HDF5/releases/hdf5-1.10/hdf5-1.10.5/src/hdf5-1.10.5.tar.gz";
    tar -xzf hdf5-1.10.5.tar.gz;
    cd hdf5-1.10.5;

    ./configure \
        --prefix=$LIB_INSTALL_DIR \
        --with-zlib=$LIB_INSTALL_DIR \
        --enable-hl \
        --enable-fortran;

    make -j "$JOBS";
    make check -j "$JOBS";
    make install;

    export HDF5=$LIB_INSTALL_DIR;
}

install_netcdf_c_library() {
    enter_temporary_download_folder;

    curl -fL -O https://downloads.unidata.ucar.edu/netcdf-c/4.9.0/netcdf-c-4.9.0.tar.gz;
    tar -xzf netcdf-c-4.9.0.tar.gz;
    cd netcdf-c-4.9.0;

    ./configure \
        --prefix=$LIB_INSTALL_DIR \
        --disable-dap;

    make -j "$JOBS";
    make check -j "$JOBS";
    make install;

    export NETCDF=$LIB_INSTALL_DIR;
}

install_netcdf_fortran_library() {
    enter_temporary_download_folder;

    curl -fL -O https://downloads.unidata.ucar.edu/netcdf-fortran/4.6.0/netcdf-fortran-4.6.0.tar.gz;
    tar -xzf netcdf-fortran-4.6.0.tar.gz;
    cd netcdf-fortran-4.6.0;

    export LIBS="-lnetcdf -lhdf5_hl -lhdf5 -lz";

    ./configure \
        --prefix=$LIB_INSTALL_DIR \
        --disable-shared;

    make -j "$JOBS";
    make check;
    make install;

    unset LIBS;
}

install_mpich() {
    enter_temporary_download_folder;

    curl -fL -O https://www.mpich.org/static/downloads/4.1.1/mpich-4.1.1.tar.gz;
    tar -xzf mpich-4.1.1.tar.gz;
    cd mpich-4.1.1;

    # gfortran >= 10 rejects the MPI argument mismatches without this flag.
    ./configure \
        --prefix=$LIB_INSTALL_DIR \
        FFLAGS="-fallow-argument-mismatch" \
        FCFLAGS="-fallow-argument-mismatch";
    make -j "$JOBS";
    make install;
}

install_libpng() {
    enter_temporary_download_folder;

    curl -fL -O https://download.sourceforge.net/libpng/libpng-1.6.37.tar.gz;
    tar -xzf libpng-1.6.37.tar.gz;
    cd libpng-1.6.37;

    ./configure --prefix=$LIB_INSTALL_DIR;
    make -j "$JOBS";
    make install;
}

install_jasper() {
    enter_temporary_download_folder;

    curl -fL -O https://www.ece.uvic.ca/~frodo/jasper/software/jasper-1.900.29.tar.gz;
    tar -xzf jasper-1.900.29.tar.gz;
    cd jasper-1.900.29;

    autoreconf -i;
    ./configure --prefix=$LIB_INSTALL_DIR;
    make -j "$JOBS";
    make install;

    export JASPERLIB=$LIB_INSTALL_DIR/lib;
    export JASPERINC=$LIB_INSTALL_DIR/include;
}

install_wrf() {
    enter_temporary_download_folder;

    curl -fL -O https://github.com/wrf-model/WRF/releases/download/v4.4.2/v4.4.2.tar.gz;
    tar -xzf v4.4.2.tar.gz;
    mv "$(tar -tzf v4.4.2.tar.gz | head -1 | cut -d/ -f1)" $WRF_INSTALL_DIR;
    cd $WRF_INSTALL_DIR;

    ./clean;
    printf '34\n1\n' | ./configure;
    sed -i "s|^FCOPTIM\s*=.*|FCOPTIM         =       $WRF_FCOPTIM|" configure.wrf;
    grep -q -- '^FCOPTIM.*-march=znver3' configure.wrf \
        || { echo "FCOPTIM was not set in configure.wrf"; return 1; };
    grep -E '^(SFC|SCC|FCOPTIM|CFLAGS_LOCAL|FCBASEOPTS_NO_G)\s*=' configure.wrf;
    ./compile -j "$JOBS" em_real 2>&1 | tee compile.log;

    for exe in wrf real ndown tc; do
        test -x main/$exe.exe || { echo "main/$exe.exe missing"; return 1; };
    done;

    export WRF_DIR=$WRF_INSTALL_DIR;
}

install_wps() {
    enter_temporary_download_folder;

    curl -fL -o WPS-4.4.tar.gz https://github.com/wrf-model/WPS/archive/refs/tags/v4.4.tar.gz;
    tar -xzf WPS-4.4.tar.gz;
    mv WPS-4.4 $WPS_INSTALL_DIR;
    cd $WPS_INSTALL_DIR;

    echo "3" | ./configure;
    ./compile 2>&1 | tee compile.log;

    for exe in geogrid metgrid ungrib; do
        test -e $exe.exe || { echo "$exe.exe missing"; return 1; };
    done;
}

pack_tarball() {
    cd $BASE_INSTALL_DIR;
    tar -czf "$OUTPUT_TARBALL" ./library ./wrf ./wps;
    ls -l "$OUTPUT_TARBALL";
}

delete_temporary_folder() {
    cd;
    rm -rf "$TMP_BUILD_DIR";
}

check_clean_install_dir() {
    # mv into an existing wrf/ or wps/ nests the new tree and compiles the old one.
    for dir in $WRF_INSTALL_DIR $WPS_INSTALL_DIR; do
        if [ -e "$dir" ]; then
            echo "$dir already exists: remove it before building.";
            return 1;
        fi;
    done;
}

main() {
    check_clean_install_dir;
    enter_temporary_download_folder;

    # Plain sequence, not an && chain: set -e does not apply inside
    # functions that are called as part of an && list.
    install_base_dependencies;
    install_zlib;
    install_hdf5;
    install_netcdf_c_library;
    install_netcdf_fortran_library;
    install_mpich;
    install_libpng;
    install_jasper;
    install_wrf;
    install_wps;
    pack_tarball;

    delete_temporary_folder;
}

main;
