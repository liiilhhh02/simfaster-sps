function [out, elapsed] = run_sps_fast(modelFile, stopTime, options)
% Build and run the optimized Rapid Accelerator target inside MATLAB.
arguments
    modelFile (1,1) string
    stopTime (1,1) double {mustBePositive,mustBeFinite} = 4
    options.Action (1,1) string {mustBeMember(options.Action, ["run","prepare","open"])} = "run"
end
totalClock = tic;
out = [];
elapsed = NaN;
project = fileparts(mfilename('fullpath'));
addpath(project);
[~, model] = fileparts(modelFile);
assert(model == "phase_inside_ABC_balanced", 'Use the original model filename.');
originalHash = '0b050e266891980fdca2a064c62e3e7245c9e1a4e6a42c8147dc3bedd6a5dd26';
assert(strcmp(file_hash(modelFile), originalHash), 'This optimization targets the original SLX.');
if bdIsLoaded(model)
    assert(strcmp(get_param(model, 'Dirty'), 'off') && ...
        strcmp(file_hash(get_param(model, 'FileName')), originalHash), ...
        'Use a clean MATLAB session or close the edited model after saving your work.');
end

solver = which('sfun_spssw_discc_DSS');
assert(~isempty(solver), ...
    'Specialized Power Systems DSS is required on the MATLAB path. See the README.');
cacheName = ['rapid-fast-o2-' computer('arch') '-' regexp(version,'^\d+(\.\d+)+','match','once')];
cache = fullfile(project, 'build', cacheName);
if ~isfolder(cache), mkdir(cache); end
targetFolder = fullfile(cache, 'slprj', 'raccel', model);
manifest = fullfile(cache, 'verified-target.mat');
fingerprint = {originalHash, solver, file_hash(solver), ...
    file_hash(fullfile(project, 'prepare_rapid_kernels.m')), ...
    file_hash(fullfile(project, 'rapid_delay_kernel.h'))};

previousFiles = Simulink.fileGenControl('getConfig');
restoreFiles = onCleanup(@() Simulink.fileGenControl('setConfig', 'Config', previousFiles));
Simulink.fileGenControl('set', 'CacheFolder', cache, 'CodeGenFolder', cache);
load_system(modelFile);
built = false;
if ~matches_cache(manifest, targetFolder, fingerprint)
    fprintf('Building optimized Rapid Accelerator target in %s\n', cache);
    buildClock = tic;
    target = build_target(model, cache, targetFolder);
    targetHash = file_hash(target);
    [~, name, extension] = fileparts(target);
    targetName = [char(name) char(extension)];
    save(manifest, 'targetHash', 'targetName', 'fingerprint');
    fprintf('One-time target build: %.2f s\n', toc(buildClock));
    built = true;
end

if options.Action == "prepare"
    return;
end
if options.Action == "open"
    open_system(model);
    set_param(model, 'SimulationMode','rapid-accelerator', 'RapidAcceleratorUpToDateCheck','off', ...
        'StopTime',num2str(stopTime,17));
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

function valid = matches_cache(manifest, targetFolder, fingerprint)
valid = false;
if ~isfile(manifest), return; end
state = load(manifest, 'targetHash', 'targetName', 'fingerprint');
if ~isfield(state, 'fingerprint') || ~isequal(state.fingerprint, fingerprint)
    return;
end
target = fullfile(targetFolder, state.targetName);
valid = isfile(target) && strcmp(file_hash(target), state.targetHash);
end

function target = build_target(model, cache, folder)
before = pwd;
restoreDirectory = onCleanup(@() cd(before));
oldOptimization = get_param(model, 'SimCompilerOptimization');
restoreModel = onCleanup(@() set_param(model, 'SimCompilerOptimization', oldOptimization, 'Dirty','off'));
set_param(model, 'SimCompilerOptimization', 'on');
cd(cache);
Simulink.BlockDiagram.buildRapidAcceleratorTarget(model);
target = find_target(model, folder);
stockHash = file_hash(target);
source = fullfile(folder, model + ".c");
if ~contains(fileread(source), '#include "rapid_delay_kernel.h"')
    prepare_rapid_kernels(source);
end
cd(folder);
% Force a recompile even on filesystems with one-second timestamp precision.
for extension = [".o", ".obj"]
    object = fullfile(folder, model + extension);
    if isfile(object), delete(object); end
end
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
assert(isfile(target) && ~strcmp(file_hash(target), stockHash), 'Optimized target was not relinked.');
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

function hex = file_hash(path)
id = fopen(path, 'rb');
assert(id >= 0, 'Cannot read %s.', path);
closeFile = onCleanup(@() fclose(id));
digest = java.security.MessageDigest.getInstance('SHA-256');
digest.update(typecast(fread(id, Inf, '*uint8'), 'int8'));
hex = lower(reshape(dec2hex(typecast(digest.digest(), 'uint8'), 2).', 1, []));
end
