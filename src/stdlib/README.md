# MufiZ Standard Library

The standard-library reference lists signatures and examples. Scripts can call core
functions such as `print`, `assert`, and `str` directly. Other functions are
available through their module exports.

```mufi
import json;
import collections as lists;
from matrix import eye;

var keys = lists.linked_list();
keys.push("name");
print(json.json_stringify(#{"name": "Mufi"}));
print(eye(2));
```

The built-in module registry lists math, collections, array, matrix, tensor, io,
types, utils, filesystem, path, time, network, json, serde, and symbolic. Functions support native
and WASI targets according to their module capabilities. Networking, for
example, provides URL utilities on both targets and HTTP on native builds.

Each module declares its exported functions with `registerExports`. Declare
a wrapper with `DefineFunction` from `src/stdlib_core.zig` to supply its name,
description, parameters, and return type. The same declarations serve
qualified imports, named imports, and CLI documentation.

## Numeric arrays

Use the `array` module for fixed-shape, row-major floating-point arrays of
any positive rank. Shape and index arguments are vectors. Dimensions may be
zero, and scalar reads and writes use one zero-based coordinate per axis.
Negative coordinates count from the end of the corresponding axis.

```mufi
import array as nd;

var samples = nd.from_vector({10, 20, 30, 40, 50, 60});
var grid = nd.reshape(samples, {2, 3});
nd.set(grid, {0, -1}, 32);
print(nd.get(grid, {0, 2}));
print(nd.shape(grid));
```

`nd.zeros(shape)` creates a zero-filled array. Use `nd.full(shape, value)`
for a different numeric fill value or to create a Boolean array.
`nd.linspace(start, stop, count)` returns a rank-1 array of equally spaced
samples. Pass `false` as the fourth argument to exclude the stop value.
A single sample is always the start value. Use `nd.arange(stop)` for a
grid starting at zero with step 1, or `nd.arange(start, stop, step)` for
a fixed positive or negative step. The stop is exclusive. A step that
points away from the stop produces an empty array.

`nd.meshgrid(x, y)` returns a pair of numeric coordinate arrays with
shape `{length(y), length(x)}` using Cartesian indexing. Pass `"ij"` to
use shape `{length(x), length(y)}`, where the first axis follows `x`.
The pair contains the X grid first in either mode.

`nd.from_vector(values)` and
`nd.from_matrix(matrix)` copy existing data into rank-1 and rank-2 arrays,
respectively. Matrix conversion preserves logical rows and columns.
`nd.reshape(array, shape)` copies data in row-major order and requires an
equal element count. `nd.shape(array)` returns a detached vector of dimensions.
The existing vector, matrix, and tensor APIs remain available during migration.

`nd.expand_dims(a, axis)` inserts a length-one axis. `nd.stack(a, b, axis)`
joins two arrays with the same shape and dtype along a new length-two
axis. Use `nd.stack_all(parts, axis?)` to stack a nonempty linked list
of equal-shaped arrays. Both stack operations return copies and default
to axis 0. Negative axes count from the result rank, so `-1` adds the
new axis at the end. `nd.unstack(a, axis?)` takes an array of rank 2 or
higher and returns one array copy per position along the selected axis,
with that axis removed. It defaults to axis 0.

`nd.squeeze(a)` removes all length-one axes. Pass an axis to remove just
that axis, which must have length one. If every axis is removed, the result
is a scalar. `nd.swapaxes(a, 0, -1)` exchanges the first and last axes.

`nd.moveaxis(a, from, to)` repositions one axis and keeps the others in
order. `nd.roll(a, shift, axis?)` shifts slices cyclically along the
selected axis, defaulting to the last. Positive shifts move slices toward
higher indices. Both functions return copies.

`nd.tile(a, repetitions)` repeats the array pattern along each axis.
Repetition counts align from the last axis. Extra leading counts add
axes, and a zero count makes that output axis empty.

`nd.split(a, sections, axis?)` returns a list of equal-sized array copies.
The axis defaults to the first axis and its length must be divisible by
the number of sections. `nd.array_split` distributes any remainder by
giving the first sections one extra slice each. `nd.split_at(a, boundaries,
axis?)` cuts at explicit positions. Negative positions count from the end
and the resolved positions must be nondecreasing. Repeated positions and
cuts at either end can produce empty chunks. Use
`nd.concatenate_all(parts, axis?)` to join a nonempty list of arrays
along one axis. The arrays must have the same dtype and match outside
that axis. The default is axis 0.

`nd.pad(a, before, after, axis?, value?)` adds constant slices before and
after an axis. It defaults to the last axis and fills added entries with
zero or false. Supply an axis and a value of the input dtype to choose a
different fill.

`nd.broadcast_to(a, shape)` copies values into a compatible target shape
using trailing-axis broadcasting. `nd.repeat(a, count)` repeats each
element in flat row-major order. Pass an axis to repeat whole slices and
preserve the rank. `nd.flip(a, axis)` reverses slice order along an axis
and defaults to the last axis. All three preserve the input dtype.

`nd.slice(array, axis, range)` copies a contiguous range and preserves rank.
Axes and endpoints can be negative. Use `start..stop` for an exclusive stop
or `start..=stop` for an inclusive stop. Exclusive stops may equal the axis
length. Out-of-bounds endpoints are errors. A descending span returns an
empty axis.

`nd.transpose(array)` copies the array with axis order reversed. Supply a
vector of axes to choose the order. For a rank-3 array,
`nd.transpose(cube, {2, 0, 1})` makes the old last axis the new first axis.
List each axis exactly once. Negative axes count from the end.

Use brackets for scalar reads and writes. Supply one coordinate per axis:
`a[i]` for rank 1, `a[row, col]` for rank 2, and `a[i, j, k]` for rank 3.
For example, `grid[0, -1] = 32` sets the last element in the first row.
A coordinate vector such as `grid[coords]` works when the indices are already
stored in one. Numeric arrays take real values and Boolean arrays take
`true` or `false`.


Use `a[start:stop]` to slice the first axis, or
`a[row_start:row_stop, col_start:col_stop]` to slice the first two axes.
Bounds are explicit, and stops are exclusive. Negative bounds count from
the end of each axis. The result keeps its rank, including trailing axes,
and owns its data. Use `nd.slice` to slice a different axis.

`foreach (value in array)` iterates along the first axis. A rank-1 array
yields numeric or Boolean scalars. Higher-rank arrays yield independent copies
with one fewer axis, so a matrix yields its rows. Use `nd.flatten(a)` to visit
all scalar elements in row-major order in a single loop.

Use `+`, `-`, `*`, and `/` for element-wise numeric array arithmetic.
Either operand can be a real scalar, and array operands use the broadcasting
rules below. Unary `-` negates every element. Use `nd.matmul(a, b)` for
matrix products on arrays. Legacy matrix values use `*` for matrix
multiplication.

Use `nd.add(a, b)`, `nd.subtract(a, b)`, `nd.multiply(a, b)`, and
`nd.divide(a, b)` for element-wise arithmetic. You can supply a real scalar
on either side. For two arrays, align dimensions from the right. Each pair
must match or have a length of one on either side. Missing leading dimensions
count as one. For example, adding a `{3}` array to a `{2, 3}` array produces
shape `{2, 3}`. Division by zero reports a typed error.

`nd.pow(a, b)`, `nd.minimum(a, b)`, and `nd.maximum(a, b)` work
element by element and broadcast their operands. Minimum and maximum
propagate NaN. For example, `nd.maximum(a, 0)` replaces negative values
with zero. `nd.clip(a, lower, upper)` applies both bounds in one pass.
The bounds may be scalars or arrays that broadcast with `a`. NaN propagates,
and a lower bound greater than its upper bound raises an error.

`nd.abs`, `nd.sqrt`, `nd.exp`, `nd.ln`, `nd.log2`, `nd.log10`,
`nd.sin`, `nd.cos`, `nd.tan`, `nd.floor`, `nd.ceil`, and `nd.round`
apply the corresponding math operation to each value and preserve the
shape. Trigonometric arguments use radians. Results are floating-point,
including NaN or infinity where appropriate. Use `nd.isnan`, `nd.isinf`,
and `nd.isfinite` to build same-shape Boolean masks.

Use `==`, `!=`, `<`, `<=`, `>`, and `>=` to compare numeric elements using
the same broadcasting rules. Each comparison returns a Boolean array when
either operand is an array. The named comparison functions, such as
`nd.equal` and `nd.greater`, also remain available. Use `nd.logical_and` and
`nd.logical_or` to combine masks and `!mask` to invert one. Use `nd.any(mask)`
or `nd.all(mask)` to get a scalar Boolean for a condition. For an empty mask,
`nd.any` returns false and `nd.all` returns true. Pass an optional zero-based
axis to reduce along that axis, with negative axes counting from the end.
This removes the axis and returns a Boolean array, or a scalar Boolean when
the input has rank 1. For example, `nd.any(a > 10, 1)` returns one Boolean per row of a matrix.

Use `a[mask]` or `nd.select(a, mask)` to copy selected elements into a
rank-1 array in row-major order. The Boolean mask must have the same shape
as `a`. Assign a scalar with `a[mask] = value`, or supply a rank-1 array
with one value per selected position. The assigned values must match the
source element type.

```mufi
var readings = nd.from_vector({1, 2, 3, 4, 5, 6});
var mask = nd.logical_and(readings >= 2, readings <= 5);
print(nd.mean(readings[mask]));
```

`nd.count_nonzero(a)` counts nonzero numeric elements or true mask elements.
Pass an axis for one count per slice, such as `nd.count_nonzero(a > 10, 1)`
for the number of matches in each row. Reducing an empty slice returns zero.
Use `nd.argwhere(a > 10)` to get the coordinates of the matches. It returns
a numeric array of shape `{matches, rank}` with one row of zero-based
coordinates per match, in row-major order. Pass those rows to
`nd.gather(a, coordinates)` to copy values into a rank-1 array. Gather
preserves the source dtype and the order of the coordinate rows. Negative
coordinates count from the end of their axis, as with bracket indexing.
Use `nd.scatter(a, coordinates, values)` to return a copy of `a` with
updated values at those coordinates. Supply either a scalar or a rank-1
array with one value per row. Values must match the source dtype. When
a coordinate repeats, its last update wins.

Use `nd.take(a, {2, 0}, 1)` to copy columns 2 and 0 of a matrix in that
order. Take accepts a numeric vector or rank-1 numeric array of indices.
It defaults to axis 0, preserves the input dtype and rank, and accepts
repeated and negative indices. Negative axes count from the end.

Use `nd.compress(a, nd.any(a > 10, 1))` to copy matrix rows with at least
one value above 10. The rank-1 Boolean mask must match the selected axis
length. The result preserves the input dtype, rank, and slice order. Pass
an axis to select along a different dimension.

`nd.where(mask, when_true, when_false)` picks a value at each position.
The mask and both choices broadcast together. Each choice can be an array
or a scalar, and both choices must be numeric or both must be Boolean.
For example, `nd.where(readings > 0, readings, 0)` replaces nonpositive
readings with zero while preserving the input shape.

`nd.sort(a)` returns an ascending copy along the last axis. Use
`nd.sort(a, 0)` to sort along the first axis instead. `nd.argsort(a)`
returns zero-based positions along the same axis in sorted order. Both
preserve the input shape, preserve the original order of ties, and place
NaNs after all numeric values.

Use `nd.take_along_axis(a, nd.argsort(a))` to apply those positions to each
slice. Pass the same axis to both functions when sorting along an axis
other than the last. The source and indices must have the same rank, and
dimensions outside the selected axis broadcast. The length along the
selected axis comes from the indices. Negative indices count from the
end of the axis.

`nd.min(a)` and `nd.max(a)` return the smallest and largest values.
`nd.argmin(a)` and `nd.argmax(a)` return zero-based indices in flattened
row-major order. Pass an axis to reduce each slice and get indices
relative to that axis. Ties use the first occurrence. If a slice contains
NaN, the value reduction returns NaN and the index reduction returns the
first NaN's index. Reducing a slice with no elements raises an error.

`nd.nansum`, `nd.nanmean`, `nd.nanmin`, and `nd.nanmax` skip NaN values.
They support whole-array and axis reductions. A slice containing only NaN
returns zero for `nansum` and NaN for the other three functions. An empty
slice returns zero for `nansum` and NaN for `nanmean`. An empty slice raises
an error for `nanmin` and `nanmax`. Infinities still participate.

`nd.nanargmin` and `nd.nanargmax` skip NaNs and return the original
zero-based index of the first extremum. Omit the axis for a flattened
index. An empty or all-NaN slice raises an error.

`nd.nanmedian(a, axis?)` and `nd.nanquantile(a, q, axis?)` skip NaNs
before computing a median or linearly interpolated quantile. Empty and
all-NaN slices return NaN.

`nd.nanvar` and `nd.nanstd` compute population variance and standard
deviation over non-NaN observations. A slice with no observations or any
infinity returns NaN. `nd.nan_to_num(a)` copies an array, replacing NaN
with zero and infinities with the largest finite magnitudes of the same
sign. Pass replacements in the order NaN, positive infinity, negative infinity.

`nd.unique(a)` returns sorted distinct values as a rank-1 array.
`nd.unique_counts(a)` returns a table with `values` and `counts` arrays.
Both process the whole input, including Boolean arrays, with false before
true. Numeric results group all NaNs at the end and treat both signed zeros
as one value.

`nd.isin(a, candidates)` returns a Boolean mask with the shape of `a`.
It checks for each value anywhere in the candidate array. The two dtypes
must match, and NaN matches NaN. `nd.searchsorted(sorted, values)` computes
insertion positions in an ascending rank-1 numeric array with NaNs last.
A single query returns a scalar, and array queries preserve their shape.
The default side is `"left"` (before duplicates). Use `"right"` to insert
after duplicates.

`nd.digitize(a, boundaries, right?)` returns bin indices with the shape
of `a`. Boundaries must be strictly increasing or strictly decreasing.
For increasing boundaries, the default returns the number of boundaries
less than or equal to each value. Pass `true` to count only strictly
smaller boundaries. For decreasing boundaries, the index is the boundary
count minus the result for the reversed boundaries. NaN queries sort
after all numeric values.

`nd.interp(queries, knots, samples)` linearly interpolates sampled data.
Knots must be finite and strictly increasing, and samples must be finite.
Both are rank-1 arrays of equal nonzero length. Queries outside the knot
range return the nearest endpoint sample. Scalar queries return a scalar,
and array queries preserve their shape. NaN queries return NaN.

`nd.union1d`, `nd.intersect1d`, `nd.setdiff1d`, and `nd.setxor1d`
return sorted distinct values from two arrays with matching dtypes.
They operate on all elements and always return rank-1 arrays. NaNs count
as one value, and signed zeros compare equal.

`nd.ptp(a, axis?)` returns maximum minus minimum. `nd.iqr(a, axis?)`
returns the 75th percentile minus the 25th using linear interpolation.
Both propagate NaN and raise an error when reducing an empty slice.
`nd.median_abs_deviation(a, axis?)` returns the median of the absolute
distances from the median, without a scaling factor. It also propagates
NaN and raises an error for empty slices.

`nd.variance(a)` and `nd.stddev(a)` compute population variance and
standard deviation. Pass an axis for one statistic per slice. A singleton
slice returns zero, an empty slice raises an error, and a slice containing
NaN or infinity returns NaN.

Use `nd.sample_covariance(a, b)` for paired vectors with an `n - 1`
denominator. A singleton pair returns NaN, and empty inputs raise an error.

`nd.covariance_matrix(a, sample?)` treats rows as observations and columns
as variables. It returns a symmetric matrix of population covariances.
Pass `true` to compute sample covariances. `nd.correlation_matrix(a)`
uses the same layout and returns Pearson correlations. Entries involving
constant columns or non-finite observations in either column are NaN.

`nd.covariance(a, b)` computes population covariance, and
`nd.correlation(a, b)` computes Pearson correlation for paired
observations in two equal-length, rank-1 numeric arrays. Empty inputs
raise an error, and correlation requires variation in both vectors.
A non-finite observation returns NaN.

`nd.quantile(a, q)` takes a fraction from 0 to 1 and interpolates linearly
between neighboring sorted values. `nd.median(a)` is the 0.5 quantile.
Pass an axis to compute a result per slice. A slice containing NaN returns
NaN, and an empty slice raises an error. `nd.percentile(a, p)` uses the
same interpolation with a value from 0 to 100. `nd.mode(a)` finds the
most frequent value and chooses the smallest on ties. It also accepts
an axis and propagates NaN.

`nd.lerp(a, b, weight)` interpolates element by element. The two endpoints
and weight broadcast together, and any operand can be a scalar as long
as at least one is an array. Weights outside 0 to 1 extrapolate.

`nd.histogram(a, bins)` counts all values in equal-width bins spanning
the array's minimum and maximum. Each bin includes its left edge, and the
last bin also includes the maximum. If all values are equal, all counts go
in the first bin. Empty arrays and non-finite values raise an error.
Use `nd.histogram_edges(a, edges)` for custom, strictly increasing
edges. It ignores finite values outside the edge range and returns
zero counts for empty data. Pass a same-shaped numeric array of finite
weights as the third argument to sum weights in each bin. `nd.bincount(labels, minlength?)` counts
nonnegative integer labels by index and optionally pads with zeros.
Pass a rank-1 array of finite weights as the third argument to sum the
weights for each label. For example, `nd.bincount(labels, 0, weights)`
sets no minimum length.

`nd.cumsum(a)` and `nd.cumprod(a)` return running sums and products as
rank-1 arrays in row-major order. Pass an axis to compute independently
along each slice and preserve the input shape. Negative axes count from
the end.

`nd.one_hot(labels, classes)` appends a class axis to a numeric label
array. It stores a 1 at the class index for each label and zeros elsewhere.
Labels must be integers from zero through `classes - 1`.
`nd.confusion_matrix(actual, predicted, classes)` counts paired labels
from arrays with the same shape. Rows represent actual classes and
columns represent predicted classes.

`nd.convolve(a, b, mode?)` computes discrete linear convolution of
two nonempty numeric vectors. The default `"full"` includes every overlap.
`"same"` returns the centered portion with the length of the larger input,
starting at index `floor((shorter_length - 1) / 2)` in the full result.
`"valid"` includes only positions where the shorter input fits entirely.

`nd.correlate(a, b, mode?)` computes lagged cross-correlation. In
`"full"` mode, lags run from `-(length(b) - 1)` through `length(a) - 1`.
`"same"` takes a centered slice with the length of the **first** input.
`"valid"` includes only complete overlaps.

`nd.cummin` and `nd.cummax` return running minima and maxima. They use
the same flattened or per-axis layout as cumulative sums. A NaN propagates
to subsequent values in its slice.

`nd.nancumsum` and `nd.nancumprod` skip NaNs in running sums and products.
Leading NaNs produce zeros for sums and ones for products. With no axis,
the result is flattened in row-major order. Passing an axis preserves
the input shape.

`nd.sliding_window(a, window, axis?)` copies each complete overlapping
window onto a new trailing axis. The selected axis, which defaults to
the last, shrinks to `axis_length - window + 1`. For example,
`nd.sliding_window(nd.arange(5), 3)` has shape `{3, 3}`.

`nd.moving_average(a, window)` computes one average per complete sliding
window along the last axis. Pass an axis as the third argument to choose
another. The window must be positive and fit the selected axis. The
output axis has length `axis_length - window + 1`. Values must be finite.

`nd.trapezoid(a, grid?, axis?)` integrates sampled values along an axis
using the trapezoidal rule. The default is unit spacing along the last
axis. Provide a scalar spacing or a rank-1 array of coordinates matching
the axis length. Coordinates are used in the given order, so descending
coordinates reverse the sign. `nd.cumulative_trapezoid` returns one
running integral per interval. A slice with fewer than two samples has
integral zero and no cumulative outputs.

`nd.gradient(a, grid?, axis?)` estimates derivatives and keeps the input
shape. It uses central differences inside the grid and one-sided differences
at the endpoints. The default is unit spacing along the last axis. The
selected axis needs at least two samples, and the grid must have nonzero
spacing or strictly monotonic coordinates.

`nd.diff(a)` subtracts each value from its successor along the last
axis. Pass a different axis to compute differences along it. The selected
axis shrinks by one, down to a minimum length of zero.

`nd.dot(a, b)` and `nd.distance(a, b)` compute the dot product and
Euclidean distance of equal-length numeric vectors. `nd.cross(a, b)`
returns the cross product of two length-three numeric vectors.
`nd.magnitude(a)` computes the Euclidean norm, `nd.normalize(a)` copies a
vector at unit length (or copies a zero vector). Supply an axis for
higher-rank arrays to normalize each slice independently.
`nd.angle_between(a, b)` returns radians between two nonzero vectors.
`nd.cosine_similarity(a, b)` compares their directions on a scale
from -1 (opposite) through 0 (orthogonal) to 1 (same direction).
These operations require finite components. Use `nd.project(a, b)`
and `nd.reject(a, b)` for the parallel and perpendicular components of
`a` relative to `b`. Both require finite, equal-length vectors and a
nonzero direction `b`.

`nd.sample_variance(a, axis?)` and `nd.sample_stddev(a, axis?)` use
`n - 1` as the denominator. Singleton slices return NaN, and empty
slices raise an error.

`nd.zscore(a, axis?)` standardizes each slice along an axis using its
mean and population standard deviation. It preserves the input shape,
defaults to the last axis, and returns NaNs for constant slices or slices
containing non-finite values.

`nd.logsumexp(a)` computes the log of the sum of exponentials without
exponentiating the original values directly. Pass an axis to reduce one
slice at a time. An empty slice returns negative infinity.
`nd.softmax(a)` normalizes exponentials along the last axis by default.
A slice containing NaN returns NaN. Softmax assigns equal weight to
positive infinities and zero to other entries. A slice containing only
negative infinities returns NaNs. `nd.log_softmax(a)` follows the same
axis and infinity rules and computes log probabilities directly, so tiny
probabilities can still have finite log values.

`nd.sigmoid(a)` applies the logistic sigmoid element by element.
`nd.softplus(a)` computes `ln(1 + exp(x))` element by element. Both preserve
the input shape and use formulas that avoid intermediate overflow.

`nd.prod(a)` multiplies all elements. Give it an axis to compute one
product per slice. An empty slice has product 1.

`nd.weighted_mean(a, weights, axis?)` averages each slice along the
selected axis using one rank-1 weight array. The default is the last
axis. Weights must be finite and nonnegative with at least one positive
value. Samples with zero weight are ignored.

`nd.sum(array)` and `nd.mean(array)` return a scalar over the whole array.
Pass a zero-based axis (negative axes count from the end) to remove that axis
and compute one result per slice. A rank-1 reduction returns a scalar. An
empty sum is zero. Mean reports an error for a slice with no elements.
When there are no slices to reduce, the result is an empty array with the
remaining dimensions.

Use `nd.matmul(left, right)` to multiply matrices over the last two axes.
Inner dimensions must match. Leading dimensions broadcast, so a single
matrix or vector can multiply every matrix in a batch. A rank-1 operand on
the left acts as a row and one on the right acts as a column. Matrix–vector
products return vectors, and two vectors return a scalar dot product.
A zero inner dimension produces zeros.

`nd.tensordot(a, b, axes?)` contracts the last axes of `a` against
the first axes of `b`, with two axes by default. Contracted axes must
match in length and order. The result lists the remaining axes of `a`
followed by those of `b`. Contracting every axis returns a scalar.
An axis count of zero forms the outer product without flattening either input.
Use `nd.tensordot(a, b, {2, 0}, {1, 0})` to pair axes explicitly. Negative
axes count from the end, and uncontracted axes keep their original order.

`nd.inner(a, b)` computes a dot product for every pairing of slices along
the last axes, which must have equal lengths. The result keeps the leading
axes of `a` followed by those of `b`. Two vectors return a scalar.
`nd.vdot(a, b)` flattens both numeric inputs in row-major order and
returns a scalar dot product. The shapes can differ if their element counts match.

`nd.block_diag(parts)` places the matrices in a nonempty linked list
along the diagonal of one array. Blocks can be rectangular and must
share a dtype. Off-block entries are zero for numeric arrays and false
for Boolean arrays.

`nd.kron(a, b)` computes a Kronecker product. It aligns axes from the
end, treating missing leading axes as length one, and multiplies the two
lengths on each axis to get the result shape.

`nd.outer(a, b)` returns a matrix of pairwise products from two numeric
vectors. `nd.diagonal(a, offset?)` copies a diagonal from the last two
axes and preserves any leading batch axes. Positive offsets select above
the main diagonal, negative offsets select below it, and offsets beyond
the matrix return a diagonal of length zero. `nd.diag(v, offset?)`
builds a square matrix with the vector on the selected diagonal and zeros
(or false for Boolean vectors) elsewhere. `nd.tril(a, offset?)` and
`nd.triu(a, offset?)` keep entries on or below or above the selected
diagonal, respectively. They operate over the last two axes and fill
discarded entries with zero or false.

Use `nd.solve(a, b)` to solve `a * x = b` with partial pivoting. The
coefficient array must be square. A right-hand side shaped `{n}` produces
a vector, and `{n, k}` solves for `k` columns and preserves that shape.
Both inputs are preserved. Non-finite inputs, zero pivots, and non-finite
results produce typed diagnostics. The solver does not estimate conditioning,
so check the residual with `nd.subtract(nd.matmul(a, x), b)`.

Use `nd.solve_triangular(a, b, lower?, unit_diagonal?)` when the
coefficient matrix is triangular. It reads the upper triangle by default.
Pass `true` for `lower` to use the lower triangle, and `true` for
`unit_diagonal` to treat diagonal entries as ones. It supports both
vector and matrix right-hand sides.

Use `nd.cho_solve(l, b)` to solve a system with coefficient matrix
`l * transpose(l)` from the lower factor returned by `nd.cholesky`.
The same factor can be reused for vector or matrix right-hand sides.
`nd.lu_solve(factors, b)` reuses the table returned by `nd.lu(a)`.
It applies the stored permutation to the right-hand side, then solves
with the lower and upper factors. `nd.qr_solve(factors, b)` reuses
the reduced `(Q, R)` pair returned by `nd.qr(a)`. It computes
`transpose(Q) * b`, then solves with `R`. For tall matrices, the
result is a least-squares solution.

For square or tall arrays with full column rank, `nd.qr(a)` returns the
reduced QR factors as a pair. Read `factors[0]` for the orthonormal columns
of `Q` and `factors[1]` for the upper-triangular `R`. For an `{m, n}` array,
the factors have shapes `{m, n}` and `{n, n}`.

`nd.least_squares(a, b)` uses Householder QR. A vector of observations
produces a rank-1 coefficient array. A matrix with one observation vector per
column produces one coefficient vector per column. The solver reports
`RankDeficient` when a column's remaining norm is too small relative to the
largest input magnitude, using machine epsilon times the row count.

```mufi
import array as nd;

var design = nd.reshape(nd.from_vector({1, 0, 1, 1, 1, 2, 1, 3}), {4, 2});
var observations = nd.from_vector({2, 2, 4, 4});
var fit = nd.least_squares(design, observations);
print(fit);
```

Use `nd.cholesky(a)` for a symmetric positive-definite square array. It
returns the lower-triangular factor `l`, so `nd.matmul(l, nd.transpose(l))`
reconstructs `a` within rounding error. Symmetry is checked to a relative
tolerance of `1e-12` per mirrored entry. The factorization uses the lower
triangle when the entries agree within that tolerance. Asymmetric or
non-positive-definite inputs produce a typed error.

Use `nd.lu(a)` to factor a square numeric array with partial pivoting.
It returns a map with `"L"` (unit lower-triangular), `"U"` (upper-triangular),
and `"P"` (row permutation) factors. The factors satisfy
`nd.matmul(factors["P"], a) = nd.matmul(factors["L"], factors["U"])` within
rounding error. A zero pivot produces a typed `SingularMatrix` error.

Use `nd.svd(a)` for the reduced singular value decomposition of a rank-2
numeric array. For shape `{m, n}` and `k = min(m, n)`, the result is a map
with `"U"` of shape `{m, k}`, `"S"` of shape `{k}`, and `"Vt"` of
shape `{k, n}`. Singular values are nonnegative and sorted largest first.
Reconstruct the input with `nd.matmul(nd.multiply(f["U"], f["S"]), f["Vt"])`.
The routine treats singular values below its dimension-scaled floating-point
threshold as zero and reports a typed numerical error if it cannot converge.

Use `nd.pinv(a)` for the Moore–Penrose pseudoinverse. An array of shape
`{m, n}` produces an array of shape `{n, m}`, including rectangular and
rank-deficient inputs. Multiply the result by a column of observations to
get the minimum-norm least-squares solution, up to the numerical cutoff.

By default, the pseudoinverse uses all singular values that survive the
SVD's numerical floor. Supply `nd.pinv(a, rcond)` to also discard values
at or below `rcond` times the largest singular value. The relative cutoff
must be finite and between `0` and `1`.

Use `nd.eigh(a)` for a real symmetric square array. It returns
`"values"` in ascending order and a `"vectors"` array whose columns are
the corresponding orthonormal eigenvectors. Negative, repeated, and zero
eigenvalues are supported. Check the result by comparing `nd.matmul(a, v)`
with `nd.multiply(v, values)`. Symmetry is checked to a relative tolerance
of `1e-12` per mirrored entry. The solver averages mirrored entries within
that tolerance and reports a typed numerical error on non-convergence.

`nd.matrix_power(a, exponent)` raises a square matrix to an integer
power using matrix multiplication. A zero exponent returns the identity.
Negative exponents require an invertible matrix.

`nd.slogdet(a)` returns a pair containing the determinant sign and
the natural log of its absolute value. For a singular matrix, the pair
is `(0, -infinity)`. This works even when the determinant itself would
overflow or underflow.

Use `nd.eye(n)` to create an identity array and `nd.det(a)` to compute a
square array's determinant. A singular array has determinant zero, and the
determinant of a `{0, 0}` array is one. The determinant accumulates diagonal
magnitudes separately from their binary exponents to avoid premature
overflow or underflow.

`nd.inv(a)` computes the inverse of a nonsingular square array by solving
against the identity. It reports a typed error for a singular input. For
solving `a * x = b`, use `nd.solve(a, b)` directly.

### Matrix inspection and construction

- `nd.rank(a, rcond?)` counts singular values using the same cutoff convention
  as `pinv`. `nd.cond(a)` returns the 2-norm condition number. It returns
  infinity for a numerically rank-deficient matrix and reports an error on
  an empty matrix.
- `nd.norm(a)` computes the Euclidean norm of the whole array, equivalent
  to `nd.norm_fro(a)`. Pass an axis to get one norm per slice. Empty slices
  return zero. Inputs must be finite.
- `nd.rms(a, axis?)` computes the root mean square across the array or
  along an axis. Inputs must be finite, and empty slices raise an error.
- `nd.trace(a, offset?)`
  sums a diagonal over the last two axes. It returns a scalar for a matrix
  and one sum per batch for higher-rank inputs.
- `nd.rref(a)` returns a map with `"matrix"` containing the reduced row-echelon
  form and `"pivots"` containing the zero-based pivot columns. Row reduction
  uses partial pivoting and a dimension-scaled floating-point tolerance.
- `nd.ones(shape)` creates a filled array. `nd.rand(shape, seed)` produces
  uniform samples in `[0, 1)`, and `nd.randn(shape, seed)` produces standard
  normal samples. Both take an explicit integer seed for reproducibility.
- `nd.concatenate(a, b, axis?)` joins two arrays with the same element type
  and matching dimensions outside the selected axis, which defaults to zero.
  `nd.flatten(a)` returns a rank-1 copy in row-major order.

Matrix literals and `matrix` module constructors return rank-2 numeric
ND-arrays. They preserve legacy matrix operator behavior, including matrix
multiplication with `*`. Row indexing returns a writable rank-1 view.
Use `nd.from_matrix` for an independent array with standard array operators.

Vector literals, `collections.fvec`, and `collections.linspace` return growable
rank-1 numeric ND-arrays. The logical length is separate from capacity, so indexing,
`len()`, `push()`, and `pop()` work with populated elements. Use
`nd.from_vector(vector)` to copy those elements into a fixed-shape array and
`nd.to_vector(array)` to copy a rank-1 numeric array into a growable ND-array.
Later changes to either object do not alter the other. Legacy vector dot
and cross products, cumulative sums and products, and adjacent differences
use the same underlying kernels as their array counterparts. Vector
serialization reads the populated elements. Legacy statistics retain their
existing sample and population conventions.

`nd.shape(a)` returns an independent rank-1 ND-array of dimension lengths.
Array constructors and reshape, broadcast, and tile accept rank-1
numeric arrays for dimension counts. Pass a rank-1 numeric array to
`nd.get` or `nd.set` to supply one coordinate per axis. Transpose axis orders, contraction axes, split boundaries, and take indices
also accept rank-1 numeric arrays. Growable numeric arrays work in all of these positions.

Use `nd.growable(capacity)` to create an empty rank-1 numeric array
with optional reserved capacity. Its `push`, `pop`, `clear`, `len`,
and `is_empty` methods operate on the logical length. Standard array
operations only see the populated elements.

Use `a[row]` or `nd.row_view(a, row)` to select a writable row of a rank-2 array.
The returned rank-1 array shares elements with its parent, so writes
through either array are visible in both.

The `tensor` module is a compatibility API over the same array kernels.
Tensors from either module can be passed between them. Legacy tensor
arithmetic still requires exactly matching shapes, and legacy transpose
expects rank 2. Use the `array` module for broadcasting or axis permutations.

### Exporting arrays

`json.json_stringify` and the JSON, YAML, and TOML serializers in `serde`
write numeric and Boolean arrays as nested sequences in row-major order.
TOML requires a table at the root, so put the array under a named key.
JSON and TOML reject non-finite array elements. YAML writes them using
its existing `.inf` and `.nan` notation.

For an exact array round trip, use `nd.to_json(a)` and `nd.from_json(text)`.
This separate JSON format stores a version, dtype (`float64` or `bool`),
the full shape, and flat row-major data. It preserves trailing dimensions
even after an empty axis. Numeric elements must be finite.

```mufi
import array as nd;

var mask = nd.greater(nd.zeros({2, 0, 3}), 0);
var restored = nd.from_json(nd.to_json(mask));
print(nd.shape(restored)); // [2.00, 0.00, 3.00]
```

Ordinary JSON, TOML, and YAML sequences can still be read with the
format-specific deserializers. Those sequences omit the dtype and any
dimensions that follow an empty axis.

## Filesystem

Import `filesystem` to work with UTF-8 files and directories.

| Function | Result |
| --- | --- |
| `read_text(path)` | File contents as a string. |
| `write_text(path, text)` | Atomically creates or replaces a file and returns `nil`. The parent directory must exist. |
| `exists(path)`, `is_file(path)`, `is_dir(path)` | Boolean. Missing paths return `false`. |
| `make_dir(path)` | Creates the directory and its missing parents and returns `nil`. |
| `list_dir(path)` | Linked list of immediate child names in filesystem order. |
| `stat(path)` | Map with `kind`, size in bytes as `size`, and Unix modification milliseconds as `mtime_ms`. The last symlink is reported as `symlink`. |
| `append_text(path, text)` | Appends UTF-8 text, creates the file if missing, and returns `nil`. |
| `copy_file(source, destination, overwrite?)` | Copies a file and returns `nil`. Pass `true` to allow replacement. |
| `rename(source, destination)` | Renames or moves a path on the same filesystem and returns `nil`. An existing destination can be replaced. |
| `remove_file(path)`, `remove_dir(path)` | Remove a file or an empty directory and return `nil`. |
| `walk_dir(path)` | Linked list of relative descendant paths in filesystem order. Symlinks appear as entries and are never traversed. Nesting is limited to 128 levels. |
| `temp_dir(parent?)` | Creates a unique directory and returns its path. The default parent is the working directory. Callers manage cleanup. |

Text operations are limited to 8 MiB. Invalid or inaccessible paths raise
typed diagnostics. Relative paths use the process working directory. On WASI,
filesystem access is limited to directories made available by the host.

## Paths

`path.join(first, ...)` joins components using the target's separator.
`path.parent(value)` returns the parent or `nil`. `path.basename(value)`
returns the last component, and `path.extension(value)` returns the last
extension including the dot, or an empty string. These functions operate
on strings without accessing the filesystem.

## Time

- `time.unix_ms()` returns Unix epoch milliseconds as a double.
- `time.monotonic_ms()` returns milliseconds from a monotonic clock as a
  double. Subtract two readings to measure elapsed time.
- `time.sleep_ms(milliseconds)` waits for a nonnegative integer number of
  milliseconds and returns `nil`. It blocks script execution during the wait.

- `time.format_iso8601(timestamp_ms)` formats whole Unix milliseconds as
  `YYYY-MM-DDTHH:MM:SS.mmmZ`.
- `time.parse_iso8601(text)` returns Unix milliseconds as a double. Use
  `YYYY-MM-DDTHH:MM:SS`, optionally one to three fractional digits after a
  decimal point, followed by `Z` or an offset such as `+05:30`.
- `time.utc_parts(timestamp_ms)` returns integer fields `year`, `month`, `day`,
  `hour`, `minute`, `second`, and `millisecond`.
- `time.from_utc_parts(parts)` requires `year`, `month`, and `day`. Omitted time
  fields default to zero. It returns Unix milliseconds as a double.

Calendar conversions support years 0001 through 9999, including dates before
1970. Invalid dates, leap seconds, and fractional-millisecond timestamps
raise typed diagnostics.

## Networking

Use `import network;` for HTTP requests and URL utilities.
You can alias the module with `import network as net;` or bind
one export with `from network import url_encode;`.

```mufi
import network;

var response = network.request("GET", "https://api.example.com/health", #{
    "headers": #{"Accept": "application/json"},
    "timeout_ms": 5000
});
print(response.get("status"));
print(response.get("body"));
```

`network.request(method, url, options?)` returns a hash map with an integer
`status`, a boolean `ok` that is true for 2xx responses, a string `body`,
and a `headers` map. Response header names are lowercase. Each value is a
linked list of strings in the order received, including when a header
appears only once. For example, `response.get("headers").get("set-cookie")`
returns the individual cookie header values, or `nil` when absent.
HTTP statuses such as 404 are returned normally. Invalid arguments,
transport failures, and responses larger than 1 MiB raise diagnostics.
`HEAD` returns an empty body. Redirects are returned to the caller as 3xx
responses.

The optional hash map accepts strings for `body`, `content_type`, and
`authorization`, a map of string names and values for `headers`, and a positive
integer for `timeout_ms`. Header names are compared case-insensitively.
Each request header may be set once, including those set through
`content_type` or `authorization`. The client manages framing and connection
headers such as `Content-Length` and `Host`. Authentication applies only to that
request.

The timeout defaults to 30,000 ms and covers connecting, sending the request,
and reading the full response, including its body. A request that exceeds
the deadline raises `HttpTimeout`. The
`http_get(url)`, `http_post(url, body)`, `http_put(url, body)`, and
`http_delete(url)` helpers return just the response body. POST and PUT
helpers send `Content-Type: application/json`.

HTTP requires a native build with networking enabled. Builds made with
`-Denable_net=false` and WASI builds report `NetworkUnavailable` for HTTP.
`parse_url`, `url_encode`, and `url_decode` work on both native and WASI.
`parse_url` leaves percent escapes intact. `url_decode` decodes such
escapes, rejects malformed escapes, and preserves literal plus signs.

### Build and resolve URLs

`url_with_query(url, params)` appends percent-encoded query parameters before
the fragment and preserves the existing query. Pass a hash map with string
values. A linked list of strings repeats the key in list order, and an empty
list adds no entries. The order of different keys follows hash-map iteration.

```mufi
var search = network.url_with_query("https://example.com/search#results",
    #{"q": "mufi lang"});
// https://example.com/search?q=mufi%20lang#results

var next = network.url_resolve("https://example.com/api/pages/1", "../pages/2");
// https://example.com/api/pages/2
```

`url_resolve(base, reference)` handles relative paths, alternate hosts,
absolute URLs, query-only references, and fragments. The base and resolved
URL must have a scheme and host. Both helpers work on native and WASI.

### Serve HTTP

```mufi
import network;

var server = network.http_listen(8080);
print("Listening at http://127.0.0.1:8080");

while (true) {
    var req = network.http_accept(server);
    if (req.get("path") == "/health") {
        network.http_respond(server, 200, "ok", #{"Content-Type": "text/plain"});
    } else {
        network.http_respond(server, 404, "Not found");
    }
}
```

- `http_listen(port, host?)` returns an integer listener handle. It binds to
  `127.0.0.1` by default. An explicit numeric IPv4 or IPv6 address selects
  another interface. Port zero asks the OS to choose a port, and
  `http_port(listener)` returns the actual bound port.
- `http_accept(listener)` blocks until it receives a request and returns
  `method`, `target`, `path`, `query`, `headers`, and `body`. The target remains
  unchanged. The path excludes the query, and the query is a raw string or
  `nil` when absent. Header names are lowercase, and repeated values are
  returned as lists.
- `http_respond(listener, status, body, headers?)` sends a final response and
  closes the client connection. The optional response headers are a map of
  strings. MufiZ sets framing headers and omits the response body for HEAD.
- `http_close(listener)` releases the listener and any pending client.
  MufiZ also releases listeners when the runtime shuts down.

Each listener handles one request at a time. Client reads and writes each
have a 10-second limit, headers are bounded at 16 KiB, and request bodies
are limited to 1 MiB. The server uses plain HTTP on native builds with
networking enabled.

#### Serve a site or JSON API

```mufi
import network;

var server = network.http_listen(8080);

while (true) {
    var req = network.http_accept(server);
    if (req.get("path") == "/health") {
        network.http_json(server, 200, #{"ready": true});
    } else {
        network.http_serve_file(server, "public", req.get("path"));
    }
}
```

Put an `index.html` file in `public/` and open `http://127.0.0.1:8080/`.
`http_html(listener, status, html)` sends a literal HTML string with a UTF-8
content type. `http_json(listener, status, value)` serializes data and sends an
`application/json` response.

`http_serve_file(listener, root, path)` serves GET and HEAD, selects a content
type from the extension, and serves `index.html` for paths ending in `/`.
Static serving requires filesystem support. It decodes path segments
without following symlinks under the configured root. Hidden files and paths outside the root receive 404. Files larger than
8 MiB receive 413, and methods other than GET and HEAD receive 405.

#### Render an HTML template

Save a developer-authored HTML file such as `views/home.html`:

```html
<!doctype html>
<h1>{{ title }}</h1>
<p>{{ count }} items</p>
```

After accepting a request, render it with a hash map of values:

```mufi
network.http_render(server, 200, "views/home.html", #{
    "title": "Mufi & Zig",
    "count": 3
});
```

`http_render(listener, status, template_path, data)` reads the template relative
to the process's working directory and sends a UTF-8 HTML response. Use
`{{ name }}` placeholders in ordinary HTML text. Strings are HTML-escaped,
numbers and booleans are printed as text, and `nil` renders as empty text.
Missing values raise `MissingTemplateValue` and identify the missing name.
Placeholders in attributes, comments, and raw-text elements are rejected.
Templates are limited to 1 MiB and rendered output to 4 MiB.

### Declare a module's exports

Each built-in module lists its public functions in its own register function.
Add a function to that module's export list to make it visible in the CLI
stdlib docs and available through qualified and named imports. The central
module registry maps module names to registration functions and may supply
non-callable namespace members such as math constants.

Namespace imports expose their own module members. Named imports bind the
requested function. Core functions are available at startup.
