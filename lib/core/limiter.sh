# shellcheck shell=bash
# Login-node CPU/thread limiter (applied only when enabled in copyet.conf and
# outside a scheduler job). Saves prior values in COPYET_ACTIVE_SAVED_LIM_* and
# restores them strictly on unload.

__COPYET_LIMITER_VARS=(
    OMP_NUM_THREADS
    MKL_NUM_THREADS
    OPENBLAS_NUM_THREADS
    VECLIB_MAXIMUM_THREADS
    NUMEXPR_NUM_THREADS
)

__copyet_limiter_in_scheduler_job() {
    [ -n "${SLURM_JOB_ID:-}" ] || [ -n "${PBS_JOBID:-}" ] || [ -n "${LSB_JOBID:-}" ]
}

__copyet_limiter_is_enabled() {
    case "${__COPYET_CFG_LIMITER_ENABLE:-0}" in
        1|true|TRUE|yes|YES|on|ON)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

__copyet_limiter_apply() {
    local cores="${__COPYET_CFG_LIMITER_CORES:-4}"
    local var="" set_var="" val_var=""

    if ! __copyet_limiter_is_enabled; then
        return 1
    fi

    if __copyet_limiter_in_scheduler_job; then
        return 1
    fi

    if [[ ! "$cores" =~ ^[1-9][0-9]*$ ]]; then
        cores="4"
    fi

    for var in "${__COPYET_LIMITER_VARS[@]}"; do
        set_var="COPYET_ACTIVE_SAVED_LIM_SET_${var}"
        val_var="COPYET_ACTIVE_SAVED_LIM_VAL_${var}"

        if [ -n "${!var+x}" ]; then
            printf -v "$set_var" '%s' "1"
            printf -v "$val_var" '%s' "${!var}"
            export "${set_var?}" "${val_var?}"
        else
            printf -v "$set_var" '%s' "0"
            export "${set_var?}"
            unset -- "$val_var"
        fi

        printf -v "$var" '%s' "$cores"
        export "${var?}"
    done

    export COPYET_ACTIVE_LIMITER_APPLIED="1"
    export COPYET_ACTIVE_LIMITER_CORES="$cores"
    return 0
}

__copyet_limiter_restore() {
    local var="" set_var="" val_var=""

    if [ "${COPYET_ACTIVE_LIMITER_APPLIED:-0}" != "1" ]; then
        return 0
    fi

    for var in "${__COPYET_LIMITER_VARS[@]}"; do
        set_var="COPYET_ACTIVE_SAVED_LIM_SET_${var}"
        val_var="COPYET_ACTIVE_SAVED_LIM_VAL_${var}"

        if [ "${!set_var:-0}" = "1" ]; then
            printf -v "$var" '%s' "${!val_var:-}"
            export "${var?}"
        else
            unset -- "$var"
        fi

        unset -- "$set_var" "$val_var"
    done

    unset COPYET_ACTIVE_LIMITER_APPLIED
    unset COPYET_ACTIVE_LIMITER_CORES
    return 0
}
