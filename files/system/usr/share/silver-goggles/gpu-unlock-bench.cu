// Tensor-core rate probe for the gpu_unlock capability.
//
// Same GEMM under four type/compute combinations. FP32 accumulate is the path
// NVIDIA caps on GeForce parts; the FP32 (no tensor core) case is the control.
// The BF16/FP32 ratio is clock-independent: ~3.2 locked, ~5.0 unlocked on GA106M.
//
// Built and run by `ujust gpu-unlock bench` inside a CUDA container with the
// host driver exposed through CDI. N defaults to 8192 and can be overridden:
//   ./bench 4096
#include <cublas_v2.h>
#include <cuda_runtime.h>
#include <cstdio>
#include <cstdlib>
#include <vector>

#define CK(x)                                                      \
	do {                                                       \
		cudaError_t err_ = (x);                            \
		if (err_ != cudaSuccess) {                         \
			fprintf(stderr, "cuda: %s\n",              \
				cudaGetErrorString(err_));         \
			return 1;                                  \
		}                                                  \
	} while (0)

#define BK(x)                                                      \
	do {                                                       \
		cublasStatus_t st_ = (x);                          \
		if (st_ != CUBLAS_STATUS_SUCCESS) {                \
			fprintf(stderr, "cublas: %d\n", (int)st_); \
			return 1;                                  \
		}                                                  \
	} while (0)

static int bench(cublasHandle_t h, int n, cudaDataType_t type,
		 cublasComputeType_t comp, int runs, double *tflops)
{
	size_t elem = (type == CUDA_R_32F) ? 4 : 2;
	void *A = nullptr, *B = nullptr, *C = nullptr;
	CK(cudaMalloc(&A, (size_t)n * n * elem));
	CK(cudaMalloc(&B, (size_t)n * n * elem));
	CK(cudaMalloc(&C, (size_t)n * n * 4));

	std::vector<unsigned char> host((size_t)n * n * elem, 0x3c);
	CK(cudaMemcpy(A, host.data(), host.size(), cudaMemcpyHostToDevice));
	CK(cudaMemcpy(B, host.data(), host.size(), cudaMemcpyHostToDevice));
	CK(cudaMemset(C, 0, (size_t)n * n * 4));

	float alpha = 1.0f, beta = 0.0f;
	cublasGemmAlgo_t algo = (comp == CUBLAS_COMPUTE_32F && type == CUDA_R_32F)
				    ? CUBLAS_GEMM_DEFAULT
				    : CUBLAS_GEMM_DEFAULT_TENSOR_OP;

	// Return the status explicitly. A lambda that only returns on the error path
	// is undefined behaviour (falling off the end of a non-void function) and gcc
	// then assumes the error branch is the only path, printing "cublas: 0" for
	// every successful call.
	auto gemm = [&]() -> cublasStatus_t {
		return cublasGemmEx(h, CUBLAS_OP_N, CUBLAS_OP_N, n, n, n, &alpha,
				    A, type, n, B, type, n, &beta, C, CUDA_R_32F,
				    n, comp, algo);
	};
	cublasStatus_t st = gemm();
	if (st != CUBLAS_STATUS_SUCCESS) {
		fprintf(stderr, "cublas: %d\n", (int)st);
		return 1;
	}
	CK(cudaDeviceSynchronize());

	cudaEvent_t start, stop;
	CK(cudaEventCreate(&start));
	CK(cudaEventCreate(&stop));
	double best = 0;
	for (int i = 0; i < runs; i++) {
		CK(cudaEventRecord(start));
		st = gemm();
		if (st != CUBLAS_STATUS_SUCCESS) {
			fprintf(stderr, "cublas: %d\n", (int)st);
			return 0;
		}
		CK(cudaEventRecord(stop));
		CK(cudaEventSynchronize(stop));
		float ms = 0;
		CK(cudaEventElapsedTime(&ms, start, stop));
		double t = 2.0 * n * n * n / (ms * 1e-3) / 1e12;
		if (t > best)
			best = t;
	}
	cudaFree(A);
	cudaFree(B);
	cudaFree(C);
	*tflops = best;
	return 0;
}

int main(int argc, char **argv)
{
	const int n = argc > 1 ? atoi(argv[1]) : 8192;
	if (n < 4096)
		fprintf(stderr,
			"note: N=%d is too small for a stable BF16/FP32 ratio; use 8192\n",
			n);
	cublasHandle_t h;
	BK(cublasCreate(&h));
	BK(cublasSetMathMode(h, CUBLAS_DEFAULT_MATH));

	struct {
		const char *name;
		cudaDataType_t type;
		cublasComputeType_t comp;
	} cases[] = {
		{"FP16 / FP32 accumulate", CUDA_R_16F, CUBLAS_COMPUTE_32F},
		{"BF16 / FP32 accumulate", CUDA_R_16BF, CUBLAS_COMPUTE_32F},
		{"TF32 / FP32 accumulate", CUDA_R_32F,
		 CUBLAS_COMPUTE_32F_FAST_TF32},
		{"FP32 (control, no tensor core)", CUDA_R_32F,
		 CUBLAS_COMPUTE_32F},
	};

	double out[4];
	for (int i = 0; i < 4; i++) {
		double value = 0;
		if (bench(h, n, cases[i].type, cases[i].comp, 5, &value) != 0) {
			fprintf(stderr,
				"bench: '%s' failed at N=%d (status above); free VRAM "
				"or an unsupported GEMM shape stops it\n",
				cases[i].name, n);
			cublasDestroy(h);
			return 1;
		}
		out[i] = value;
		printf("%-34s %7.2f TFLOPS\n", cases[i].name, out[i]);
	}
	printf("BF16/FP32 ratio: %.2f  (GA106M: ~3.2 locked, ~5.0 unlocked)\n",
	       out[3] > 0 ? out[1] / out[3] : 0.0);

	cublasDestroy(h);
	return 0;
}
