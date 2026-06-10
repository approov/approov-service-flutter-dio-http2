import 'approov_service.dart';
import 'approov_transport_core.dart';

class ApproovDioTransportCore extends ApproovTransportCore {
  const ApproovDioTransportCore();

  @override
  int get currentConfigEpoch => ApproovService.currentConfigEpoch;

  @override
  void invalidatePinningForHost(String host) {
    ApproovService.invalidatePinningForHost(host);
  }

  @override
  Future<ApproovPinningConfig> preparePinningForUri(Uri uri) {
    return ApproovService.preparePinningForUri(uri);
  }

  @override
  Future<ApproovPreparedRequest> prepareTransportRequest(
    ApproovTransportRequest request,
  ) {
    return ApproovService.prepareTransportRequest(request);
  }
}
