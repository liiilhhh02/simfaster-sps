function [out, elapsed] = run_sps_fast(modelFile, stopTime, options)
% Build and run the optimized Rapid Accelerator target inside MATLAB.
arguments
    modelFile (1,1) string
    stopTime (1,1) double {mustBePositive,mustBeFinite} = 4
    options.Action (1,1) string {mustBeMember(options.Action, ["run","prepare","open"])} = "run"
    options.Rebuild (1,1) logical = false
end
totalClock = tic;
out = [];
elapsed = NaN;
project = char(canonical_path(fileparts(mfilename('fullpath'))));
addpath(project);
patchKernels = @prepare_rapid_kernels;
modelFile = canonical_path(modelFile);
[~, model] = fileparts(modelFile);
assert(isfile(modelFile), 'Model file not found: %s.', modelFile);
if bdIsLoaded(model)
    assert(strcmp(canonical_path(get_param(model, 'FileName')), modelFile), ...
        'Close the other loaded model named %s before running this file.', model);
    assert(strcmp(get_param(model, 'Dirty'), 'off'), 'Save the model before running it.');
end

solver = which('sfun_spssw_discc_DSS');
assert(~isempty(solver), ...
    'Specialized Power Systems DSS is required on the MATLAB path. See the README.');
cacheName = ['rapid-fast-' computer('arch') '-' regexp(version,'^\d+(\.\d+)+','match','once')];
cacheRoot = fullfile(project, 'build', cacheName, model);
if ~isfolder(cacheRoot), mkdir(cacheRoot); end
manifest = fullfile(cacheRoot, 'latest.mat');
fingerprint = {file_stamp(modelFile), file_stamp(solver), ...
    file_stamp(fullfile(project, 'run_sps_fast.m')), ...
    file_stamp(fullfile(project, 'prepare_rapid_kernels.m')), ...
    file_stamp(fullfile(project, 'rapid_delay_kernel.h'))};
[cache, kernels] = find_cache(manifest, cacheRoot, model, fingerprint);
built = options.Rebuild || strlength(cache) == 0;
if built
    cache = string(tempname(cacheRoot));
    mkdir(cache);
end
targetFolder = fullfile(cache, 'slprj', 'raccel', model);

previousFiles = Simulink.fileGenControl('getConfig');
restoreFiles = onCleanup(@() Simulink.fileGenControl('setConfig', 'Config', previousFiles));
Simulink.fileGenControl('set', 'CacheFolder', cache, 'CodeGenFolder', cache);
load_system(modelFile);
if built
    fprintf('Building Rapid Accelerator target in %s\n', cache);
    buildClock = tic;
    [target, kernels] = build_target(model, cache, targetFolder, patchKernels);
    assert(isequal(file_stamp(modelFile), fingerprint{1}), ...
        'The model file changed during the build. Run again with the saved model.');
    targetStamp = file_stamp(target);
    pending = tempname(cacheRoot) + ".mat";
    save(pending, 'cache', 'targetStamp', 'fingerprint', 'kernels');
    [ok, message] = movefile(pending, manifest, 'f');
    assert(ok, '%s', message);
    fprintf('Target build: %.2f s\n', toc(buildClock));
end
if isempty(kernels)
    fprintf('Using standard Rapid Accelerator. No supported optimization patterns matched.\n');
else
    fprintf('Enabled optimizations: %s\n', strjoin(kernels, ', '));
end

if options.Action == "prepare"
    return;
end
if options.Action == "open"
    open_system(model);
    set_param(model, 'SimulationMode','rapid-accelerator', 'RapidAcceleratorUpToDateCheck','off', ...
        'StopTime',num2str(stopTime,17));
    set_param(model, 'Dirty', 'off');
    % Keep the generated files available to the Simulink Run button.
    clear restoreFiles
    Simulink.fileGenControl('set', 'CacheFolder', cache, 'CodeGenFolder', cache);
    return;
end

input = Simulink.SimulationInput(model);
input = input.setModelParameter('StopTime', num2str(stopTime,17), ...
    'SimulationMode', 'rapid-accelerator', 'RapidAcceleratorUpToDateCheck', 'off');
simClock = tic;
out = sim(input);
elapsed = toc(simClock);
assert(out.tout(end) == stopTime, 'Simulation stopped before requested StopTime.');
disp(out.SimulationMetadata.TimingInfo);
fprintf('MATLAB sim: %.6f s, %d time points.\n', elapsed, numel(out.tout));
if ~built
    fprintf('MATLAB entry through result: %.6f s.\n', toc(totalClock));
end
end

function [cache, kernels] = find_cache(manifest, cacheRoot, model, fingerprint)
cache = "";
kernels = strings(1,0);
if ~isfile(manifest), return; end
state = load(manifest, 'cache', 'targetStamp', 'fingerprint', 'kernels');
if ~all(isfield(state, {'cache', 'targetStamp', 'fingerprint', 'kernels'})) || ...
        ~isequal(state.fingerprint, fingerprint)
    return;
end
[parent, ~] = fileparts(state.cache);
folder = fullfile(state.cache, 'slprj', 'raccel', model);
target = state.targetStamp{1};
if strcmp(parent, cacheRoot) && strcmp(fileparts(target), folder) && ...
        isfile(target) && isequal(file_stamp(target), state.targetStamp)
    cache = state.cache;
    kernels = state.kernels;
end
end

function [target, kernels] = build_target(model, cache, folder, patchKernels)
before = pwd;
restoreDirectory = onCleanup(@() cd(before));
oldOptimization = get_param(model, 'SimCompilerOptimization');
restoreModel = onCleanup(@() set_param(model, 'SimCompilerOptimization', oldOptimization, 'Dirty','off'));
set_param(model, 'SimCompilerOptimization', 'on');
cd(cache);
Simulink.BlockDiagram.buildRapidAcceleratorTarget(model);
target = find_target(model, folder);
source = fullfile(folder, model + ".c");
if isfile(source)
    kernels = patchKernels(source);
else
    kernels = strings(1,0);
end
if isempty(kernels)
    return;
end
cd(folder);
% Force a recompile even on filesystems with one-second timestamp precision.
for extension = [".o", ".obj"]
    object = fullfile(folder, model + extension);
    if isfile(object), delete(object); end
end
delete(target);
if ispc
    script = model + ".bat";
    assert(isfile(script), 'MATLAB did not generate the Windows build script %s.', script);
    status = system(['call ' char(script)]);
else
    make = fullfile(matlabroot, 'bin', computer('arch'), 'gmake');
    assert(isfile(make), 'Cannot find MATLAB gmake: %s.', make);
    % Keep the generated target's floating-point rules and use the measured optimization level.
    makefile = model + ".mk";
    settings = fileread(makefile);
    tuned = strrep(settings, '-O3 -ffp-contract=off', '-O2 -ffp-contract=off');
    if ~strcmp(settings, tuned)
        fid = fopen(makefile, 'w');
        assert(fid >= 0, 'Cannot write %s.', makefile);
        closeMakefile = onCleanup(@() fclose(fid));
        assert(fwrite(fid, tuned, 'char') == numel(tuned), 'Incomplete write to %s.', makefile);
        clear closeMakefile
    end
    command = java.util.ArrayList;
    command.add(char(make));
    command.add('-f');
    command.add(char(model + ".mk"));
    sysProcess = java.lang.ProcessBuilder(command);
    sysProcess.directory(java.io.File(char(folder)));
    outputFile = fullfile(folder, 'sps-build.log');
    sysProcess.redirectErrorStream(true);
    sysProcess.redirectOutput(java.io.File(char(outputFile)));
    child = sysProcess.start();
    status = child.waitFor();
    if status ~= 0, fprintf('%s\n', fileread(outputFile)); end
end
assert(status == 0, 'Optimized Rapid Accelerator target failed to compile.');
assert(isfile(target), 'Optimized target was not relinked.');
end

function path = find_target(model, folder)
if ispc
    extensions = [".dll", ".exe", "." + mexext];
elseif ismac
    extensions = ".dylib";
else
    extensions = [".so", ""];
end
paths = fullfile(folder, model + extensions);
paths = paths(isfile(paths));
assert(~isempty(paths), 'Cannot find the local Rapid Accelerator target.');
path = paths(1);
end

function stamp = file_stamp(path)
file = java.io.File(char(path));
stamp = {string(file.getCanonicalPath()), file.lastModified(), file.length()};
end

function path = canonical_path(path)
file = java.io.File(char(path));
path = string(file.getCanonicalPath());
end
