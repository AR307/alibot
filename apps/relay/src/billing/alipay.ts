import { AlipaySdk } from 'alipay-sdk';

/** A merchant's Alipay open platform app: nekodot's own, or later a user's for their Dot. */
export interface AlipayMerchant {
  appId: string;
  /** The app's private key, PEM (PKCS#8 or PKCS#1). */
  privateKey: string;
  /** Alipay's public key for this app, PEM. */
  alipayPublicKey: string;
  /** https://openapi.alipay.com/gateway.do, or the sandbox gateway. */
  gateway: string;
}

/** Where the payer pays: the web cashier with its QR code, or the Alipay app on the phone. */
export type PayChannel = 'page' | 'app';

export interface PaymentOrder {
  outTradeNo: string;
  /** Yuan, two decimals at most. */
  amount: number;
  subject: string;
  channel: PayChannel;
  expiresAt: Date;
}

export type PaymentState =
  | { state: 'paid'; tradeNo: string; amount: number }
  | { state: 'pending' }
  | { state: 'closed' }
  | { state: 'missing' };

/** Alipay's time format, Beijing time. */
function beijing(date: Date) {
  return new Date(date.getTime() + 8 * 3600_000).toISOString().slice(0, 19).replace('T', ' ');
}

/**
 * Alipay basic collection (Vibe Pay 基础收款): 电脑网站支付 for the web cashier and APP 支付
 * for the Alipay app, the asynchronous notification and the trade query. It knows nothing
 * about what is bought.
 */
export class AlipayPayments {
  private readonly sdk: AlipaySdk;
  constructor(
    readonly merchant: AlipayMerchant,
    private readonly notifyUrl: string,
  ) {
    this.sdk = new AlipaySdk({
      appId: merchant.appId,
      privateKey: merchant.privateKey,
      alipayPublicKey: merchant.alipayPublicKey,
      gateway: merchant.gateway,
      keyType: merchant.privateKey.includes('BEGIN RSA PRIVATE KEY') ? 'PKCS1' : 'PKCS8',
      timeout: 15_000,
    });
  }

  /** The cashier URL to open (page), or the order string the Alipay app takes (app). */
  create(order: PaymentOrder): string {
    const bizContent = {
      out_trade_no: order.outTradeNo,
      total_amount: order.amount.toFixed(2),
      subject: order.subject,
      time_expire: beijing(order.expiresAt),
    };
    if (order.channel === 'page')
      return this.sdk.pageExecute('alipay.trade.page.pay', 'GET', {
        bizContent: { ...bizContent, product_code: 'FAST_INSTANT_TRADE_PAY' },
        notifyUrl: this.notifyUrl,
      });
    return this.sdk.sdkExecute('alipay.trade.app.pay', {
      bizContent: { ...bizContent, product_code: 'QUICK_MSECURITY_PAY' },
      notifyUrl: this.notifyUrl,
    });
  }

  /** Whether an asynchronous notification was signed by Alipay for this merchant. */
  verify(form: Record<string, string>) {
    return form.app_id === this.merchant.appId && this.sdk.checkNotifySignV2(form);
  }

  async state(outTradeNo: string): Promise<PaymentState> {
    const result = await this.sdk.exec('alipay.trade.query', {
      bizContent: { out_trade_no: outTradeNo },
    });
    if (result.code !== '10000') {
      if (result.subCode === 'ACQ.TRADE_NOT_EXIST') return { state: 'missing' };
      throw new Error('Alipay: ' + (result.subMsg ?? result.msg));
    }
    switch (result.tradeStatus as string) {
      case 'TRADE_SUCCESS':
      case 'TRADE_FINISHED':
        return {
          state: 'paid',
          tradeNo: String(result.tradeNo),
          amount: Number(result.totalAmount),
        };
      case 'TRADE_CLOSED':
        return { state: 'closed' };
      default:
        return { state: 'pending' };
    }
  }

  async close(outTradeNo: string) {
    await this.sdk.exec('alipay.trade.close', { bizContent: { out_trade_no: outTradeNo } });
  }
}
