function defaults = prepare_sps_steps(modelFile, sweepFile, stepBlocks)
% Create an SLX copy with named runtime variables for Step final values.
arguments
    modelFile (1,1) string
    sweepFile (1,1) string
    stepBlocks (1,1) struct = struct('LoadStepA1', "Step1", 'LoadStepA2', "Step2")
end
modelFile = string(java.io.File(char(modelFile)).getCanonicalPath());
sweepFile = string(java.io.File(char(sweepFile)).getCanonicalPath());
[~, source, sourceExt] = fileparts(modelFile);
[folder, model, targetExt] = fileparts(sweepFile);
assert(isfile(modelFile) && strcmpi(sourceExt, '.slx'), 'Provide an existing SLX model.');
assert(isfolder(folder) && strcmpi(targetExt, '.slx') && isvarname(model) && ...
    ~strcmpi(source, model) && ~isfile(sweepFile) && ~bdIsLoaded(model), ...
    'Choose a new SLX path with a different, valid model name in an existing directory.');
names = fieldnames(stepBlocks).';
assert(~isempty(names), 'Specify at least one Step block.');
paths = string(struct2cell(stepBlocks));
assert(all(strlength(paths) > 0) && numel(unique(paths)) == numel(names), ...
    'Each variable must refer to a distinct Step block path relative to the model.');

[ok, message] = copyfile(modelFile, sweepFile);
assert(ok, '%s', message);
try
    load_system(sweepFile);
    workspace = get_param(model, 'ModelWorkspace');
    assert(strcmp(workspace.DataSource, 'Model File'), ...
        'The sweep copy requires a model workspace stored in the SLX file.');
    defaults = struct();
    for index = 1:numel(names)
        name = names{index};
        block = model + "/" + paths(index);
        assert(strcmp(get_param(block, 'BlockType'), 'Step'), '%s must be a Step block.', block);
        value = str2double(get_param(block, 'After'));
        assert(isfinite(value) && isreal(value), '%s must have a numeric scalar final value.', block);
        assert(~hasVariable(workspace, name), 'The model workspace already defines %s.', name);
        defaults.(name) = value;
        assignin(workspace, name, value);
        set_param(block, 'After', name);
    end
    save_system(model);
catch exception
    if bdIsLoaded(model), close_system(model, 0); end
    delete(sweepFile);
    rethrow(exception);
end
close_system(model, 0);
end
