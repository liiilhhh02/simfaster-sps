function compare_runs(referenceFile, candidateFile)
% Fail if a saved series differs from the reference, including signed zeros.
reference = load(referenceFile, 'out');
candidate = load(candidateFile, 'out');
baseline = reference.out;
tested = candidate.out;
assert(isequal(sort(baseline.who), sort(tested.who)), 'Output names differ.');
exact = true;
names = string(baseline.who);
for name = reshape(names, 1, [])
    exact = compare_value(name, baseline.get(name), tested.get(name)) && exact;
end
assert(exact, 'SPS comparison failed.');
end

function exact = compare_value(name, original, result)
assert(strcmp(class(original), class(result)), 'Output type differs for %s.', name);
if isnumeric(original)
    exact = compare_array(name, original, result);
elseif isa(original, 'Simulink.SimulationData.Dataset')
    assert(isequal(original.getElementNames(), result.getElementNames()), ...
        'Logged signal names differ for %s.', name);
    exact = true;
    for index = 1:original.numElements
        x = original.getElement(index);
        y = result.getElement(index);
        exact = compare_value(name + "." + index + "(" + string(x.Name) + ")", ...
            x.Values, y.Values) && exact;
    end
elseif isa(original, 'timeseries')
    exact = compare_array(name + ".time", original.Time, result.Time);
    exact = compare_array(name + ".values", original.Data, result.Data) && exact;
elseif isstruct(original) && isfield(original, 'time') && isfield(original, 'signals')
    assert(numel(original.signals) == numel(result.signals), 'Signal counts differ for %s.', name);
    exact = compare_array(name + ".time", original.time, result.time);
    for index = 1:numel(original.signals)
        exact = compare_array(name + ".values", ...
            original.signals(index).values, result.signals(index).values) && exact;
    end
else
    error('Unsupported output type for %s: %s.', name, class(original));
end
end

function exact = compare_array(name, original, result)
if ~isequal(size(original), size(result))
    fprintf('%s: expected size %s, got %s\n', ...
        name, mat2str(size(original)), mat2str(size(result)));
    exact = false;
    return;
end
assert(strcmp(class(original), class(result)) && isreal(original) && isreal(result), ...
    'Data types differ or are complex in %s.', name);
different = 0;
first = 0;
peak = 0;
for start = 1:250000:numel(original)
    indices = start:min(start + 249999, numel(original));
    x = original(indices);
    y = result(indices);
    assert(all(isfinite(x(:))) && all(isfinite(y(:))), 'Nonfinite samples in %s.', name);
    if isfloat(x)
        mismatched = typecast(x(:), 'uint8') ~= typecast(y(:), 'uint8');
        mismatched = any(reshape(mismatched, [], numel(x)), 1);
    else
        mismatched = x(:) ~= y(:);
    end
    if any(mismatched) && first == 0
        first = start - 1 + find(mismatched, 1);
    end
    different = different + nnz(mismatched);
    peak = max(peak, max(abs(double(x(:)) - double(y(:)))));
end
fprintf('%s: %d samples, %d bitwise differences, max |difference| = %.17g\n', ...
    name, numel(original), different, peak);
if first
    fprintf('  first difference at linear index %d: %.17g vs %.17g\n', ...
        first, original(first), result(first));
end
exact = different == 0;
end
