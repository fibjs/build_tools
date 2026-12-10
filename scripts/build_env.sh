#!/bin/bash

# Arrays should return with newlines so we can do something like "${output##*$'\n'}" to get the last line
IFS=$'\n'

NONINTERACTIVE=true
PROCEED=0
OS=$(uname)
ARCH=$(uname -m)
SUDO_LOCATION=$(command -v sudo)

if [[ $OS == "Linux" ]]; then
    [[ ! -e /etc/os-release ]] && echo " - /etc/os-release not found! It seems you're attempting to use an unsupported Linux distribution." && exit 1
    . /etc/os-release
elif [[ $OS == "Darwin" ]]; then
    export NAME=$(sw_vers -productName)
    BREW_PATH=$(brew --prefix)
fi

APTGET=apt
YUM=yum
BREW=brew

if [[ $- == *i* ]]; then         # Disable if the shell isn't interactive (avoids: tput: No value for $TERM and no -T specified)
    export COLOR_NC=$(tput sgr0) # No Color
    export COLOR_RED=$(tput setaf 1)
    export COLOR_GREEN=$(tput setaf 2)
    export COLOR_YELLOW=$(tput setaf 3)
    export COLOR_BLUE=$(tput setaf 4)
    export COLOR_MAGENTA=$(tput setaf 5)
    export COLOR_CYAN=$(tput setaf 6)
    export COLOR_WHITE=$(tput setaf 7)
fi

# Execution helpers; necessary for BATS testing and log output in buildkite

function execute() {
    echo "--- Executing: $@"
    "$@"
}

function execute_always() {
    ORIGINAL_DRYRUN=$DRYRUN
    DRYRUN=false
    execute "$@"
    DRYRUN=$ORIGINAL_DRYRUN
}

function set_system_vars() {
    if [[ $OS == "Darwin" ]]; then
        export OS_VER=$(sw_vers -productVersion)
        export OS_MAJ=$(echo "${OS_VER}" | cut -d'.' -f1)
        export OS_MIN=$(echo "${OS_VER}" | cut -d'.' -f2)
        export OS_PATCH=$(echo "${OS_VER}" | cut -d'.' -f3)
        export MEM_GIG=$(($(sysctl -in hw.memsize) / 1024 / 1024 / 1024))
    else
        export MEM_GIG=$(((($(cat /proc/meminfo | grep MemTotal | awk '{print $2}') / 1000) / 1000)))
    fi
    local IFS=' '
    set $(df -k . | tail -1)
    export DISK_INSTALL=$1
    export DISK_TOTAL=$(($2 / 1024 / 1024))
    export DISK_AVAIL=$(($4 / 1024 / 1024))
    # For a basic hueristic here, let's require at least 2GB of available RAM per parallel job.
    # CPU_CORES is the number of logical cores available.
    export JOBS=${JOBS:-$((MEM_GIG / 2 >= CPU_CORES ? CPU_CORES : MEM_GIG / 2))}
}

function install_package() {
    if [[ $OS == "Linux" ]]; then
        EXECUTION_FUNCTION="execute"
        [[ $2 == "WETRUN" ]] && EXECUTION_FUNCTION="execute_always"
        ([[ $2 =~ "--" ]] || [[ $3 =~ "--" ]]) && OPTIONS="${2}${3}"
        # Can't use $SUDO_COMMAND: https://askubuntu.com/questions/953485/where-do-i-find-the-sudo-command-environment-variable
        [[ $CURRENT_USER != "root" ]] && [[ ! -z $SUDO_LOCATION ]] && NEW_SUDO_COMMAND="$SUDO_LOCATION -E"
        ([[ $NAME =~ "Amazon Linux" ]] || [[ $NAME =~ "CentOS" ]] || [[ $NAME =~ "Fedora" ]]) && eval $EXECUTION_FUNCTION $NEW_SUDO_COMMAND $YUM $OPTIONS install -y $1
        ([[ $NAME =~ "Ubuntu" ]] || [[ $NAME =~ "Debian" ]]) && eval $EXECUTION_FUNCTION $NEW_SUDO_COMMAND $APTGET $OPTIONS install -y $1
    fi
    true # Required; Weird behavior without it
}

function ensure_homebrew() {
    echo "${COLOR_CYAN}[Ensuring HomeBrew installation]${COLOR_NC}"
    if ! BREW=$(command -v brew); then
        while true; do
            [[ $NONINTERACTIVE == false ]] && printf "${COLOR_YELLOW}Do you wish to install HomeBrew? (y/n)?${COLOR_NC}" && read -p " " PROCEED
            echo ""
            case $PROCEED in
            "") echo "What would you like to do?" ;;
            0 | true | [Yy]*)
                execute "${XCODESELECT}" --install 2>/dev/null || true
                if ! execute "${RUBY}" -e "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/master/install)"; then
                    echo "${COLOR_RED}Unable to install HomeBrew!${COLOR_NC}" && exit 1
                else BREW=$(command -v brew); fi
                break
                ;;
            1 | false | [Nn]*)
                echo "${COLOR_RED} - User aborted required HomeBrew installation.${COLOR_NC}"
                exit 1
                ;;
            *) echo "Please type 'y' for yes or 'n' for no." ;;
            esac
        done
    else
        echo " - HomeBrew installation found @ ${BREW}"
    fi
}

function ensure_yum_packages() {
    ([[ -z "${1}" ]] || [[ ! -f "${1}" ]]) && echo "\$1 must be the location of your dependency file!" && exit 1
    DEPS_FILE="${TEMP_DIR}/$(basename ${1})"
    # Create temp file so we can add to it
    cat $1 >$DEPS_FILE
    if [[ ! -z "${2}" ]]; then   # Handle EXTRA_DEPS passed in and add them to temp DEPS_FILE
        printf "\n" >>$DEPS_FILE # Avoid needing a new line at the end of deps files
        OLDIFS="$IFS"
        IFS=$''
        _2=("$(echo $2 | sed 's/-qa /-qa\n/g')")
        for ((i = 0; i < ${#_2[@]}; i++)); do echo "${_2[$i]}\n" | sed 's/-qa\\n/-qa/g' >>$DEPS_FILE; done
    fi
    while true; do
        [[ $NONINTERACTIVE == false ]] && printf "${COLOR_YELLOW}Do you wish to update YUM repositories? (y/n)?${COLOR_NC}" && read -p " " PROCEED
        echo ""
        case $PROCEED in
        "") echo "What would you like to do?" ;;
        0 | true | [Yy]*)
            execute eval $([[ $CURRENT_USER == "root" ]] || echo $SUDO_LOCATION -E) $YUM -y update
            break
            ;;
        1 | false | [Nn]*)
            echo " - Proceeding without update!"
            break
            ;;
        *) echo "Please type 'y' for yes or 'n' for no." ;;
        esac
    done
    echo "${COLOR_CYAN}[Ensuring package dependencies]${COLOR_NC}"
    OLDIFS="$IFS"
    IFS=$','
    # || [[ -n "$testee" ]]; needed to see last line of deps file (https://stackoverflow.com/questions/12916352/shell-script-read-missing-last-line)
    while read -r testee tester || [[ -n "$testee" ]]; do
        if [[ ! -z $(eval $tester $testee) ]]; then
            echo " - ${testee} ${COLOR_GREEN}ok${COLOR_NC}"
        else
            DEPS=$DEPS"${testee} "
            echo " - ${testee} ${COLOR_RED}NOT${COLOR_NC} found!"
            ((COUNT += 1))
        fi
    done <$DEPS_FILE
    IFS=$OLDIFS
    OLDIFS="$IFS"
    IFS=$' '
    echo ""
    if [[ $COUNT > 0 ]]; then
        while true; do
            [[ $NONINTERACTIVE == false ]] && printf "${COLOR_YELLOW}Do you wish to install missing dependencies? (y/n)?${COLOR_NC}" && read -p " " PROCEED
            echo ""
            case $PROCEED in
            "") echo "What would you like to do?" ;;
            0 | true | [Yy]*)
                for DEP in $DEPS; do
                    install_package $DEP
                done
                break
                ;;
            1 | false | [Nn]*)
                echo " ${COLOR_RED}- User aborted installation of required dependencies.${COLOR_NC}"
                exit
                ;;
            *) echo "Please type 'y' for yes or 'n' for no." ;;
            esac
        done
        echo ""
    else
        echo "${COLOR_GREEN} - No required package dependencies to install.${COLOR_NC}"
        echo ""
    fi
    IFS=$OLDIFS
}

function ensure_brew_packages() {
    ([[ -z "${1}" ]] || [[ ! -f "${1}" ]]) && echo "\$1 must be the location of your dependency file!" && exit 1
    DEPS_FILE="${TEMP_DIR}/$(basename ${1})"
    # Create temp file so we can add to it
    cat $1 >$DEPS_FILE
    if [[ ! -z "${2}" ]]; then   # Handle EXTRA_DEPS passed in and add them to temp DEPS_FILE
        printf "\n" >>$DEPS_FILE # Avoid needing a new line at the end of deps files
        OLDIFS="$IFS"
        IFS=$''
        _2=("$(echo $2 | sed 's/-s /-s\n/g')")
        for ((i = 0; i < ${#_2[@]}; i++)); do echo "${_2[$i]}\n" | sed 's/-s\\n/-s/g' >>$DEPS_FILE; done
    fi
    echo "${COLOR_CYAN}[Ensuring HomeBrew dependencies]${COLOR_NC}"
    OLDIFS="$IFS"
    IFS=$','
    # || [[ -n "$nmae" ]]; needed to see last line of deps file (https://stackoverflow.com/questions/12916352/shell-script-read-missing-last-line)
    while read -r name path || [[ -n "$name" ]]; do
        if [[ -f $BREW_PATH/$path ]] || [[ -d $BREW_PATH/$path ]]; then
            echo " - ${name} ${COLOR_GREEN}ok${COLOR_NC}"
            continue
        fi
        # resolve conflict with homebrew glibtool and apple/gnu installs of libtool
        if [[ "${testee}" == "/usr/local/bin/glibtool" ]]; then
            if [ "${tester}" "/usr/local/bin/libtool" ]; then
                echo " - ${name} ${COLOR_GREEN}ok${COLOR_NC}"
                continue
            fi
        fi
        DEPS=$DEPS"${name} "
        echo " - ${name} ${COLOR_RED}NOT${COLOR_NC} found!"
        ((COUNT += 1))
    done <$DEPS_FILE
    if [[ $COUNT > 0 ]]; then
        echo ""
        while true; do
            [[ $NONINTERACTIVE == false ]] && printf "${COLOR_YELLOW}Do you wish to install missing dependencies? (y/n)${COLOR_NC}" && read -p " " PROCEED
            echo ""
            case $PROCEED in
            "") echo "What would you like to do?" ;;
            0 | true | [Yy]*)
                execute "${XCODESELECT}" --install 2>/dev/null || true
                while true; do
                    [[ $NONINTERACTIVE == false ]] && printf "${COLOR_YELLOW}Do you wish to update HomeBrew packages first? (y/n)${COLOR_NC}" && read -p " " PROCEED
                    case $PROCEED in
                    "") echo "What would you like to do?" ;;
                    0 | true | [Yy]*)
                        echo "${COLOR_CYAN}[Updating HomeBrew]${COLOR_NC}" && execute brew update
                        break
                        ;;
                    1 | false | [Nn]*)
                        echo " - Proceeding without update!"
                        break
                        ;;
                    *) echo "Please type 'y' for yes or 'n' for no." ;;
                    esac
                done
                echo "${COLOR_CYAN}[Installing HomeBrew Dependencies]${COLOR_NC}"
                execute eval $BREW install $DEPS
                IFS="$OIFS"
                break
                ;;
            1 | false | [Nn]*)
                echo " ${COLOR_RED}- User aborted installation of required dependencies.${COLOR_NC}"
                exit
                ;;
            *) echo "Please type 'y' for yes or 'n' for no." ;;
            esac
        done
    else
        echo "${COLOR_GREEN} - No required package dependencies to install.${COLOR_NC}"
        echo ""
    fi
}

function ensure_apt_packages() {
    ([[ -z "${1}" ]] || [[ ! -f "${1}" ]]) && echo "\$1 must be the location of your dependency file!" && exit 1
    DEPS_FILE="${TEMP_DIR}/$(basename ${1})"
    # Create temp file so we can add to it
    cat $1 >$DEPS_FILE
    if [[ ! -z "${2}" ]]; then   # Handle EXTRA_DEPS passed in and add them to temp DEPS_FILE
        printf "\n" >>$DEPS_FILE # Avoid needing a new line at the end of deps files
        OLDIFS="$IFS"
        IFS=$''
        _2=("$(echo $2 | sed 's/-s /-s\n/g')")
        for ((i = 0; i < ${#_2[@]}; i++)); do echo "${_2[$i]}" >>$DEPS_FILE; done
    fi
    echo "${COLOR_CYAN}[Ensuring package dependencies]${COLOR_NC}"
    OLDIFS="$IFS"
    IFS=$','
    # || [[ -n "$testee" ]]; needed to see last line of deps file (https://stackoverflow.com/questions/12916352/shell-script-read-missing-last-line)
    while read -r testee tester || [[ -n "$testee" ]]; do
        if [[ ! -z $(eval $tester $testee 2>/dev/null) ]]; then
            echo " - ${testee} ${COLOR_GREEN}ok${COLOR_NC}"
        else
            DEPS=$DEPS"${testee} "
            echo " - ${testee} ${COLOR_RED}NOT${COLOR_NC} found!"
            ((COUNT += 1))
        fi
    done <$DEPS_FILE
    IFS=$OLDIFS
    OLDIFS="$IFS"
    IFS=$' '
    if [[ $COUNT > 0 ]]; then
        echo ""
        while true; do
            [[ $NONINTERACTIVE == false ]] && printf "${COLOR_YELLOW}Do you wish to install missing dependencies? (y/n)?${COLOR_NC}" && read -p " " PROCEED
            echo ""
            case $PROCEED in
            "") echo "What would you like to do?" ;;
            0 | true | [Yy]*)
                for DEP in $DEPS; do
                    install_package $DEP
                done
                break
                ;;
            1 | false | [Nn]*)
                echo " ${COLOR_RED}- User aborted installation of required dependencies.${COLOR_NC}"
                exit
                ;;
            *) echo "Please type 'y' for yes or 'n' for no." ;;
            esac
        done
    else
        echo "${COLOR_GREEN} - No required package dependencies to install.${COLOR_NC}"
        echo ""
    fi
    IFS=$OLDIFS
}

# ===============================================================

# The vender checkout is expected at <WORK_ROOT>/vender, so that out/ and bin/
# always live next to the checkout.  That holds for both entry points:
#   * fibjs (vender is a submodule):  <fibjs>/vender
#   * vender CI (checked out via actions/checkout path: vender)
# Repositories that merely vendor build_tools in a subdirectory (addon
# repositories such as fib-jieba use <repo>/fib-addon/build_tools) keep the
# historical layout: the outputs belong to the repository root, which is the
# directory of the entry script.
VENDER_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export VENDER_ROOT

if [[ "$WORK_ROOT" == "" ]]; then
    if [[ "$(basename "${VENDER_ROOT}")" == "vender" ]]; then
        WORK_ROOT="$(dirname "${VENDER_ROOT}")"
    elif [[ -n "${BUILD_ENTRY}" ]]; then
        # A repository that does not carry the checkout as <root>/vender (the
        # addon repositories) states where the build has to be started; that is
        # the directory a build image re-enters as well.
        WORK_ROOT="${BUILD_ENTRY}"
    else
        WORK_ROOT="$(cd "$(dirname "$0")" && pwd)"
    fi
    export WORK_ROOT
    FRESH_WORK_ROOT=1
fi

# Target platform and architecture, plus the docker dispatch.  This does not
# depend on how WORK_ROOT was determined: an entry script may preset it (the
# build_tools self test does), and a cross build must still enter the image.
args=$@

for i in $@; do
    case $i in
    ia32 | x64 | arm | arm64 | mips64 | ppc64 | s390x | riscv64 | loong64 | loong64ow)
        BUILD_ARCH=$i
        ;;
    linux | alpine | android)
        BUILD_DOCKER=$i
        args="${args/$BUILD_DOCKER/}"
        ;;
    esac
done

if [[ $BUILD_DOCKER ]]; then
    # The architecture the daemon runs, which is the one its containers execute
    # without emulation.  Docker spells 64-bit x86 amd64 and 32-bit x86 386, the
    # build spells them x64 and ia32; the two agree on every other architecture.
    DAEMON_ARCH=$(docker version --format '{{.Server.Arch}}' 2>/dev/null)
    case "${DAEMON_ARCH}" in
    amd64) DAEMON_ARCH=x64 ;;
    386 | i386) DAEMON_ARCH=ia32 ;;
    esac

    # Without an architecture the build targets the machine it runs on, as it
    # does without docker; a cross build has to be asked for.  The architecture
    # goes into the container as well: normally its image is native and would
    # detect the same target, but the cross image of that architecture runs on
    # another one and would otherwise build for the wrong target.
    if [[ "${BUILD_ARCH}" == "" ]]; then
        BUILD_ARCH="${DAEMON_ARCH:-x64}"
        args="${args} ${BUILD_ARCH}"
    fi

    # Pick the image.  The architecture tagged images are built for one target
    # from any host: they carry a cross toolchain (and qemu) so an x64 host can
    # produce arm64 output.  A host whose own architecture matches the target
    # pays for that twice, since the whole image is then emulated.  The -native
    # variant of an image is the same recipe on a native base image, so it only
    # exists - and is only usable - for a host of that architecture.  Use it when
    # it is present, which keeps the emulating image for everyone else.
    # BUILD_IMAGE names the image outright and skips the choice.
    if [[ "$BUILD_IMAGE" == "" ]]; then
        BUILD_IMAGE="fibjs/${BUILD_DOCKER}-build-env:${BUILD_ARCH}"

        case "${BUILD_ARCH}" in
        x64) TARGET_ARCH=amd64 ;;
        ia32) TARGET_ARCH=386 ;;
        *) TARGET_ARCH="${BUILD_ARCH}" ;;
        esac

        if [[ "${DAEMON_ARCH}" == "${BUILD_ARCH}" ]]; then
            NATIVE_IMAGE="${BUILD_IMAGE}-native"
            # The tag states an intent, not a fact: an image built for another
            # architecture would die on exec, so ask the image itself.
            if [[ "$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "${NATIVE_IMAGE}" 2>/dev/null)" == "linux/${TARGET_ARCH}" ]]; then
                BUILD_IMAGE="${NATIVE_IMAGE}"
            else
                echo " - ${NATIVE_IMAGE} is not available locally; docker pull it to build natively"
            fi
        fi
    fi
    echo " - using docker image ${BUILD_IMAGE}"

    if [ -t 1 ]; then DOCKER_TTY='ti'; else DOCKER_TTY='i'; fi

    # The user the build runs as inside the container.  The owner of the work
    # tree prevails over the caller: a build started by root (sudo, or a raw
    # `docker run`, whose container runs as root) must not leave root-owned
    # files in a tree owned by a normal user - they break every later non-root
    # build with permission errors that look like compiler failures.
    USER_ID=$(id -u)
    USER_NAME="${USER:-$(id -un)}"
    WORK_OWNER_UID=$(stat -c %u "${WORK_ROOT}" 2>/dev/null) || WORK_OWNER_UID=0
    if [[ ${WORK_OWNER_UID} != 0 && ${USER_ID} == 0 ]]; then
        USER_ID=${WORK_OWNER_UID}
        USER_NAME=$(getent passwd "${USER_ID}" 2>/dev/null | cut -d: -f1)
        [[ -z "${USER_NAME}" ]] && USER_NAME="builder"
        echo " - building as ${USER_NAME} (uid ${USER_ID}), the owner of ${WORK_ROOT}, instead of root"
    fi

    # Pass the layout environment into the container: inside it the paths
    # cannot always be re-derived (build_tools may be the repository root).
    DOCKER_ENV="-e VENDER_ROOT=${VENDER_ROOT} -e WORK_ROOT=${WORK_ROOT} -e BUILD_ENTRY=${BUILD_ENTRY:-${VENDER_ROOT}} -e EXTRA_DEPS_DIR=${EXTRA_DEPS_DIR}"
    if [[ $USER_ID == 0 ]]; then
        echo " - warning: building as root; files under ${WORK_ROOT} will be owned by root"
        docker run -${DOCKER_TTY} --rm -v ${WORK_ROOT}:${WORK_ROOT} ${DOCKER_ENV} ${BUILD_IMAGE} \
            bash -c "cd ${BUILD_ENTRY:-${VENDER_ROOT}} && bash build ${args}"
    else
        docker run -${DOCKER_TTY} --rm -v ${WORK_ROOT}:${WORK_ROOT} ${DOCKER_ENV} ${BUILD_IMAGE} \
            bash -c "cd ${BUILD_ENTRY:-${VENDER_ROOT}} && bash /usr/build_user.sh ${USER_NAME} ${USER_ID} && sudo -E -u ${USER_NAME} bash build ${args}"
    fi
    exit $?
fi

if [[ "${FRESH_WORK_ROOT}" == "1" ]]; then

    TEMP_DIR=${WORK_ROOT}/out
    if [ ! -e "${TEMP_DIR}" ]; then
        mkdir "${TEMP_DIR}"
    fi

    if [[ $CC == "" ]]; then
        # Dependencies of this repository, plus the ones the entry point adds
        # through EXTRA_DEPS_DIR (fibjs needs e.g. the GTK headers).  Both lists
        # are merged, so the check runs once.
        merge_deps() {
            local out="$1"
            shift
            local f

            : > "${out}"
            for f in "$@"; do
                if [[ -n "${f}" && -f "${f}" ]]; then
                    cat "${f}" >> "${out}"
                fi
            done

            # the same dependency is listed by more than one repository
            if [[ -s "${out}" ]]; then
                sort -u "${out}" -o "${out}"
            fi
        }

        # The checker copies the file it is given into TEMP_DIR, so keep the
        # merged list somewhere else.
        DEPS_DIR="${WORK_ROOT}/out/deps"
        mkdir -p "${DEPS_DIR}"

        if [[ $OS == "Darwin" ]]; then
            merge_deps "${DEPS_DIR}/darwin_deps" "${VENDER_ROOT}/tools/darwin_deps" "${WORK_ROOT}/tools/darwin_deps" "${EXTRA_DEPS_DIR}/darwin_deps"
            if [[ -s "${DEPS_DIR}/darwin_deps" ]]; then
                ensure_brew_packages "${DEPS_DIR}/darwin_deps"
            fi
        elif [[ $OS == "Linux" ]]; then
            if [[ $NAME =~ "Ubuntu" ]] || [[ $NAME =~ "Debian" ]]; then
                merge_deps "${DEPS_DIR}/ubuntu_deps" "${VENDER_ROOT}/tools/ubuntu_deps" "${WORK_ROOT}/tools/ubuntu_deps" "${EXTRA_DEPS_DIR}/ubuntu_deps"
                if [[ -s "${DEPS_DIR}/ubuntu_deps" ]]; then
                    ensure_apt_packages "${DEPS_DIR}/ubuntu_deps"
                fi
            elif [[ $NAME =~ "CentOS" ]] || [[ $NAME =~ "Fedora" ]]; then
                merge_deps "${DEPS_DIR}/centos_deps" "${VENDER_ROOT}/tools/centos_deps" "${WORK_ROOT}/tools/centos_deps" "${EXTRA_DEPS_DIR}/centos_deps"
                if [[ -s "${DEPS_DIR}/centos_deps" ]]; then
                    ensure_yum_packages "${DEPS_DIR}/centos_deps"
                fi
            fi
        fi
    fi
fi
