#!/usr/bin/env julia
# CLI runner for one Coop `Acoustics` folder: rigs A and B (New_device/A, New_device/B) and the old
# device (Old_device), through `run_contiguous_folders_multitdoa_2` (see src/run_multitdoa_2.jl).
# `run_all` in that file does the same in a REPL; this script is the command-line entry point.
#
# Usage:
#   julia --project=. src/runners.jl <input_folder> <output_folder> [options]
#   julia src/runners.jl <input_folder> <output_folder> [options]
#
#   <input_folder>   An `Acoustics` folder holding any of New_device/A, New_device/B, Old_device.
#                    Missing devices are skipped (unless named with --only).
#   <output_folder>  Results base directory (created if needed; must not be inside the input folder).
#                    Each device's results land in <output_folder>/<A|B|Old_device>, as the runner
#                    appends the device folder's basename.
#
# Options:
#   -h, --help             Print this help and exit.
#   --only=A,B,Old         Run only these devices (comma-separated; default: every device present).
#   --methods=Impulse1,..  Only these MULTITDOA_VARIANTS (default: all of them).
#   --dry-run              Validate the arguments and print what would run, without loading anything.
#   --render               Render the overlay video (render=true).
#   --sync-refit           Refit the video/audio sync instead of reusing a cached sync_affine.json.
#   --click-features       Also write the click feature table.
#   --click-trains         Also write the click trains (implies --click-features).
#
# Exit status: 0 = every selected device completed, 1 = at least one selected device failed,
# 2 = bad arguments / nothing to run. One device failing does not stop the others.
#
# Example (the 14_12_2026 Two-ways set):
#   julia --project=. src/runners.jl \
#       "$HOME/mnt/data/Coop/Two-ways/Single/Do,Ao,Gn,Gr/5. 14_12_2026/Acoustics" \
#       "$HOME/mnt/results/acoustics/Single-Do,Ao,Gn,Gr-5. 14_12_2026-Acoustics"

using Pkg

const _RUNNER_DEVICES = (
    ("A",   (input) -> joinpath(input, "New_device", "A"),  :A),
    ("B",   (input) -> joinpath(input, "New_device", "B"),  :B),
    ("Old", (input) -> joinpath(input, "Old_device"),       :Old),
)

function _runner_usage(io)
    println(io, """
    Usage: julia --project=. src/runners.jl <input_folder> <output_folder> [options]

      <input_folder>   Acoustics folder with any of New_device/A, New_device/B, Old_device.
      <output_folder>  Results base directory; results go to <output>/<A|B|Old_device>.
                       Must not be inside the input folder.

    Options:
      -h, --help             Show this help.
      --only=A,B,Old         Run only these devices (default: all present).
      --methods=Impulse1,..  Only these MULTITDOA_VARIANTS (default: all).
      --dry-run              Validate and print the plan without running.
      --render               Render the overlay video.
      --sync-refit           Refit the sync instead of reusing a cached sync_affine.json.
      --click-features       Also write the click feature table.
      --click-trains         Also write the click trains (implies --click-features).

    Exit status: 0 all selected devices completed, 1 a selected device failed, 2 bad arguments.
    """)
    return nothing
end

# (present, selected) per device, in canonical A, B, Old order. Missing --only names are an error.
function _runner_plan(input, only)
    plan = Tuple{String,String,Symbol,Bool}[]   # (name, folder, rig, present)
    for (name, folder_of, rig) in _RUNNER_DEVICES
        push!(plan, (name, folder_of(input), rig, isdir(folder_of(input))))
    end
    if only !== nothing
        names = unique([strip(s) for s in split(only, ",") if !isempty(strip(s))])
        bad = setdiff(names, first.(plan))
        isempty(bad) || error("Unknown device(s) in --only: $(join(bad, ", ")) (choose from A, B, Old).")
        isempty(names) && error("--only was given but names no device (choose from A, B, Old).")
        for (name, folder, rig, present) in plan
            name in names && !present &&
                error("--only names device $name, but $(folder) does not exist.")
        end
        plan = [p for p in plan if p[1] in names]
    end
    return plan
end

function _parse_runner_args(args)
    positional = String[]
    only = nothing; methods = nothing
    opts = (dry_run=false, render=false, sync_refit=false, click_features=false, click_trains=false)
    i = 1
    while i <= length(args)
        a = args[i]
        if a in ("-h", "--help")
            _runner_usage(stdout)
            exit(0)
        elseif a in ("--dry-run", "--render", "--sync-refit", "--click-features", "--click-trains")
            opts = (dry_run=opts.dry_run || a == "--dry-run", render=opts.render || a == "--render",
                    sync_refit=opts.sync_refit || a == "--sync-refit",
                    click_features=opts.click_features || a == "--click-features",
                    click_trains=opts.click_trains || a == "--click-trains")
        elseif startswith(a, "--only=")
            only = split(a, "="; limit=2)[2]
        elseif a == "--only"
            i += 1; i <= length(args) || error("--only needs a value, e.g. --only=A,B")
            only = args[i]
        elseif startswith(a, "--methods=")
            methods = [strip(s) for s in split(split(a, "="; limit=2)[2], ",") if !isempty(strip(s))]
            isempty(methods) && error("--methods was given but names no method.")
        elseif startswith(a, "--")
            error("Unknown option: $a")
        else
            push!(positional, a)
        end
        i += 1
    end
    length(positional) == 2 || error("Expected exactly two positional arguments: <input_folder> <output_folder> (got $(length(positional))).")
    return positional[1], positional[2], only, methods, opts
end

function main(args)
    local input, output, only, methods, opts
    try
        input, output, only, methods, opts = _parse_runner_args(args)
    catch err
        @error sprint(showerror, err)
        _runner_usage(stderr)
        return 2
    end
    input, output = abspath(input), abspath(output)
    if !isdir(input)
        @error "Input folder does not exist: $input"
        return 2
    end
    if isfile(output)
        @error "Output path is a file, not a folder: $output"
        return 2
    end
    if output == input || startswith(output, input * "/")
        @error "Output folder must not be inside the input folder: $output (input: $input)"
        return 2
    end
    local plan
    try
        plan = _runner_plan(input, only)
    catch err
        @error sprint(showerror, err)
        return 2
    end
    isempty(plan) && (@error "No device folder found under $input (looked for New_device/A, New_device/B, Old_device)."; return 2)
    plan = filter(p -> p[4], plan)  # drop missing devices (only reachable without --only)
    isempty(plan) && (@error "No device folder found under $input (looked for New_device/A, New_device/B, Old_device)."; return 2)

    println("Input:  $input")
    println("Output: $output")
    for (name, folder, rig, _) in plan
        println("  $name: $folder  (rig: $rig)")
    end
    opts.dry_run && (println("Dry run: nothing was run."); return 0)

    Pkg.activate(normpath(joinpath(@__DIR__, "..")))
    include(joinpath(@__DIR__, "run_example.jl"))
    include(joinpath(@__DIR__, "run_multitdoa_2.jl"))
    # The runner functions above were just defined, so call the loop in the latest world
    # (calling them directly from main() would fail: method too new for main's world age).
    return Base.invokelatest(run_devices, plan, output, opts, methods)
end

# Runs each device in `plan` through run_contiguous_folders_multitdoa_2, clearing the rig after each.
# A device failing does not stop the others. Returns 0 if all completed, 1 if any failed.
function run_devices(plan, output, opts, methods)
    failures = String[]
    for (name, folder, rig, _) in plan
        @info "Running device $name: $folder"
        try
            if rig === :Old
                set_rig_calibration!(joinpath(normpath(joinpath(@__DIR__, "..")), "rigs", "calf_hk_old.json"))
            else
                set_rig_calibration!(rig)
            end
            kw = (; res_dir=output, render=opts.render, sync_refit=opts.sync_refit,
                  click_features=opts.click_features || opts.click_trains, click_trains=opts.click_trains)
            result = methods === nothing ?
                run_contiguous_folders_multitdoa_2(folder; kw...) :
                run_contiguous_folders_multitdoa_2(folder; kw..., methods=methods)
            try
                report(name, result)
            catch err
                @warn "Device $name completed, but its summary could not be printed" exception=(err, catch_backtrace())
            end
        catch err
            @error "Device $name failed: $folder" exception=(err, catch_backtrace())
            push!(failures, name)
        finally
            try
                clear_rig_calibration!()
            catch err
                @warn "Could not clear the rig calibration after device $name" exception=(err, catch_backtrace())
            end
        end
    end
    if isempty(failures)
        println("Done: all selected devices completed. Results in $output")
        return 0
    end
    @error "Finished with failures: $(join(failures, ", ")). Successful devices' results are in $output"
    return 1
end

if abspath(PROGRAM_FILE) == @__FILE__
    exit(main(ARGS))
end
