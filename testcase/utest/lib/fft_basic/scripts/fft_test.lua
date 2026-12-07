local fft_test = {}

local fft_suite = {}

local all_cases = {
    "ifft_without_twiddles",
    "q15_conditional_scale_exp",
}

for _, case_name in ipairs(all_cases) do
    fft_suite["test_fft_utest_" .. case_name] = (function(cn)
        return function()
            assert(fft and type(fft.utest) == "function", "fft.utest 不存在")
            local ok = fft.utest(cn)
            assert(ok == true, string.format("fft.utest(%s) 应返回 true, 实际返回 %s", cn, tostring(ok)))
        end
    end)(case_name)
end

fft_test.fft_suite = fft_suite

return fft_test
