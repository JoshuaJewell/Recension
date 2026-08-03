using Images
using ImageTransformations

const HAMMING_MATCH_THRESHOLD = 16

## Perceptual hash robust to brightness/contrast shifts and moderate
## recompression: compares each pixel to its right-hand neighbour on an
## 8x9 greyscale thumbnail, giving 64 gradient-direction bits.
function dhash(img)
    g = Gray.(img)
    small = imresize(g, (8, 9))
    h = UInt64(0)
    k = 0
    for r in 1:8, c in 1:8
        if Float64(small[r, c]) < Float64(small[r, c + 1])
            h |= (UInt64(1) << k)
        end
        k += 1
    end
    return h
end

hamming_distance(a::UInt64, b::UInt64) = count_ones(xor(a, b))
