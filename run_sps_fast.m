function [out, elapsed, timing] = run_sps_fast(modelFile, stopTime, options)
% Build and run the optimized Rapid Accelerator target inside MATLAB.
arguments
    modelFile (1,1) string
    stopTime (1,1) double {mustBePositive,mustBeFinite} = 4
    options.Action (1,1) string {mustBeMember(options.Action, ["run","prepare","open"])} = "run"
    options.Rebuild (1,1) logical = false
    options.ParameterSets struct {mustBeNonempty} = struct()
end
totalClock = tic;
out = [];
elapsed = NaN;
timing = struct('Built', false, 'BuildSeconds', 0, 'StockBuildSeconds', 0, ...
    'KernelRebuildSeconds', 0, 'ParameterSeconds', [], 'TotalSeconds', NaN);
fields = fieldnames(options.ParameterSets);
assert(options.Action == "run" || (isempty(fields) && isscalar(options.ParameterSets)), ...
    'ParameterSets requires Action="run".');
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
[cache, kernels, rtp] = find_cache(manifest, cacheRoot, model, fingerprint);
built = options.Rebuild || strlength(cache) == 0;
timing.Built = built;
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
    [target, kernels, rtp, timing.StockBuildSeconds, timing.KernelRebuildSeconds] = ...
        build_target(model, cache, targetFolder, patchKernels);
    assert(isequal(file_stamp(modelFile), fingerprint{1}), ...
        'The model file changed during the build. Run again with the saved model.');
    targetStamp = file_stamp(target);
    pending = tempname(cacheRoot) + ".mat";
    save(pending, 'cache', 'targetStamp', 'fingerprint', 'kernels', 'rtp');
    [ok, message] = movefile(pending, manifest, 'f');
    assert(ok, '%s', message);
    timing.BuildSeconds = toc(buildClock);
    fprintf('Target build: %.2f s (stock %.2f s, kernel rebuild %.2f s)\n', ...
        timing.BuildSeconds, timing.StockBuildSeconds, timing.KernelRebuildSeconds);
end
if isempty(kernels)
    fprintf('Using standard Rapid Accelerator. No supported optimization patterns matched.\n');
else
    fprintf('Enabled optimizations: %s\n', strjoin(kernels, ', '));
end

if options.Action == "prepare"
    timing.TotalSeconds = toc(totalClock);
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
    timing.TotalSeconds = toc(totalClock);
    return;
end

baseInput = Simulink.SimulationInput(model);
baseInput = baseInput.setModelParameter('StopTime', num2str(stopTime,17), ...
    'SimulationMode', 'rapid-accelerator', 'RapidAcceleratorUpToDateCheck', 'off');
if ~isempty(fields)
    check_tunable_names(rtp, fields);
end
count = numel(options.ParameterSets);
elapsed = zeros(1, count);
timing.ParameterSeconds = zeros(1, count);
for index = 1:count
    input = baseInput;
    if ~isempty(fields)
        parameterClock = tic;
        namesAndValues = [fields.'; struct2cell(options.ParameterSets(index)).'];
        parameterSet = Simulink.BlockDiagram.modifyTunableParameters(rtp, namesAndValues{:});
        input = input.setModelParameter('RapidAcceleratorParameterSets', parameterSet);
        timing.ParameterSeconds(index) = toc(parameterClock);
        fprintf('Case %d/%d parameter setup: %.6f s\n', index, count, timing.ParameterSeconds(index));
    end
    simClock = tic;
    result = sim(input);
    elapsed(index) = toc(simClock);
    assert(result.tout(end) == stopTime, 'Simulation stopped before requested StopTime.');
    if index == 1
        out = result;
    else
        out(index) = result;
    end
    disp(result.SimulationMetadata.TimingInfo);
    fprintf('MATLAB sim: %.6f s, %d time points.\n', elapsed(index), numel(result.tout));
end
timing.TotalSeconds = toc(totalClock);
if ~built
    fprintf('MATLAB entry through result: %.6f s.\n', timing.TotalSeconds);
end
end

function check_tunable_names(rtp, fields)
names = strings(0,1);
for group = reshape(rtp.parameters, 1, [])
    if ~isempty(group.map)
        names = [names; string({group.map.Identifier}).']; %#ok<AGROW>
    end
end
for name = string(fields).'
    assert(nnz(names == name) == 1, 'simfaster:InvalidTunableParameter', ...
        '%s must identify one tunable parameter in the built Rapid Accelerator target.', name);
end
end

function [cache, kernels, rtp] = find_cache(manifest, cacheRoot, model, fingerprint)
cache = "";
kernels = strings(1,0);
rtp = [];
if ~isfile(manifest), return; end
state = load(manifest);
if ~all(isfield(state, {'cache', 'targetStamp', 'fingerprint', 'kernels', 'rtp'})) || ...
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
    rtp = state.rtp;
end
end

function [target, kernels, rtp, stockSeconds, kernelSeconds] = build_target(model, cache, folder, patchKernels)
before = pwd;
restoreDirectory = onCleanup(@() cd(before));
oldOptimization = get_param(model, 'SimCompilerOptimization');
restoreModel = onCleanup(@() set_param(model, 'SimCompilerOptimization', oldOptimization, 'Dirty','off'));
set_param(model, 'SimCompilerOptimization', 'on');
cd(cache);
stockClock = tic;
rtp = Simulink.BlockDiagram.buildRapidAcceleratorTarget(model);
stockSeconds = toc(stockClock);
kernelClock = tic;
target = find_target(model, folder);
source = fullfile(folder, model + ".c");
if isfile(source)
    kernels = patchKernels(source);
else
    kernels = strings(1,0);
end
if isempty(kernels)
    kernelSeconds = toc(kernelClock);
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
        % The generated object rules depend on the original makefile's timestamp.
        % Use a separate input to keep the stock support objects reusable.
        makefile = "sps-tuned.mk";
        fid = fopen(makefile, 'w');
        assert(fid >= 0, 'Cannot write %s.', makefile);
        closeMakefile = onCleanup(@() fclose(fid));
        assert(fwrite(fid, tuned, 'char') == numel(tuned), 'Incomplete write to %s.', makefile);
        clear closeMakefile
    end
    command = java.util.ArrayList;
    command.add(char(make));
    command.add('-f');
    command.add(char(makefile));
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
kernelSeconds = toc(kernelClock);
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
