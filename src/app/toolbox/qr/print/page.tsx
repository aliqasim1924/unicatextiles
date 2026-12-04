"use client";

import { useSearchParams } from "next/navigation";
import { QRCode } from "@/components/qr/QRCode";
import { useEffect, useState, useRef } from "react";
import { supabaseBrowserClient } from "@/lib/supabase/browserClient";
import { generateLabelPdf, LABEL_SIZE_MM, COMPANY_ADDRESS, type LabelPdfRow } from "@/lib/qr/generateLabelPdf";
import { getRollQrValue } from "@/lib/qr/getRollQrValue";

type QRData = LabelPdfRow;

function getHeaderColorClass(gsm: number | string | null | undefined): string {
  const numericGsm = gsm != null ? Number(gsm) : null;

  if (numericGsm === 400) {
    return "bg-green-600";
  } else if (numericGsm === 500) {
    return "bg-blue-600";
  }
  return "bg-red-600";
}

export default function QRPrintPage() {
  const searchParams = useSearchParams();
  const rollIdsParam = searchParams.get("rollIds");
  const rollIds = rollIdsParam?.split(",").filter(Boolean) || [];
  const type = (searchParams.get("type") || "base_fabric") as "base_fabric" | "finished_fabric";

  // Extract issue/order reference params for the PDF naming and sequence calculation
  const issueNoParam = searchParams.get("issueNo");
  const orderRefParam = searchParams.get("orderRef");
  const issueIdParam = searchParams.get("issueId");

  const [qrData, setQrData] = useState<QRData[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [pdfError, setPdfError] = useState<string | null>(null);
  const [isGeneratingPdf, setIsGeneratingPdf] = useState(false);
  const hasLoadedRef = useRef(false);

  useEffect(() => {
    if (hasLoadedRef.current) return;

    if (rollIds.length === 0) {
      setError("No rolls selected for printing.");
      setIsLoading(false);
      hasLoadedRef.current = true;
      return;
    }

    async function fetchQRData() {
      try {
        setIsLoading(true);
        setError(null);

        if (type === "base_fabric") {
          const { data, error: fetchError } = await supabaseBrowserClient
            .from("base_fabric_rolls")
            .select(
              `
              id,
              qr_code,
              roll_no,
              length_m,
              actual_gsm,
              base_fabric_orders:base_fabric_order_id (
                order_no,
                loom_no,
                base_fabric_items:base_fabric_item_id (
                  name,
                  gsm
                )
              )
            `
            )
            .in("id", rollIds);

          if (fetchError) throw fetchError;

          const byId = new Map((data || []).map((row: any) => [row.id, row]));
          const mapped = rollIds
            .map((id) => byId.get(id))
            .filter(Boolean)
            .map((row: any, index: number) => {
              const order = Array.isArray(row.base_fabric_orders)
                ? row.base_fabric_orders[0]
                : row.base_fabric_orders;
              const item = order?.base_fabric_items
                ? Array.isArray(order.base_fabric_items)
                  ? order.base_fabric_items[0]
                  : order.base_fabric_items
                : null;

              return {
                qr_code: row.qr_code || row.roll_no || `BFR-${row.id.slice(0, 8)}`,
                roll_no: row.roll_no || `BFR-${row.id.slice(0, 8)}`,
                serial_no: index + 1,
                type: "base_fabric" as const,
                length_m: row.length_m !== null && row.length_m !== undefined ? Number(row.length_m) : null,
                order_no: order?.order_no || null,
                fabric_name: item?.name || null,
                gsm:
                  row.actual_gsm !== null && row.actual_gsm !== undefined
                    ? Number(row.actual_gsm)
                    : item?.gsm !== null && item?.gsm !== undefined
                      ? Number(item.gsm)
                      : null,
                loom_no: order?.loom_no ?? null,
              };
            });

          setQrData(mapped);
        } else {
          // Calculate prior active rolls offset if an issueId was provided
          let priorActiveRollsCount = 0;
          if (issueIdParam) {
            const { data: issueData } = await supabaseBrowserClient
              .from("finished_fabric_store_issues")
              .select("order_id, issue_no")
              .eq("id", issueIdParam)
              .single();

            if (issueData?.order_id && issueData?.issue_no != null) {
              const { data: priorIssues } = await supabaseBrowserClient
                .from("finished_fabric_store_issues")
                .select(`id, finished_fabric_store_issue_items ( id, roll_id )`)
                .eq("order_id", issueData.order_id)
                .lt("issue_no", issueData.issue_no);

              const priorIssueIds = (priorIssues || []).map((i: any) => i.id);

              if (priorIssueIds.length > 0) {
                const { data: priorReturns } = await supabaseBrowserClient
                  .from("finished_fabric_store_issue_returns")
                  .select(`finished_fabric_store_issue_return_items ( roll_id )`)
                  .in("issue_id", priorIssueIds)
                  .neq("status", "REVERSED");

                const priorReturnedRollIds = new Set<string>();
                (priorReturns || []).forEach((ret: any) => {
                  (ret.finished_fabric_store_issue_return_items || []).forEach((ri: any) => {
                    if (ri.roll_id) priorReturnedRollIds.add(ri.roll_id);
                  });
                });

                (priorIssues || []).forEach((pi: any) => {
                  (pi.finished_fabric_store_issue_items || []).forEach((item: any) => {
                    if (!item.roll_id || !priorReturnedRollIds.has(item.roll_id)) {
                      priorActiveRollsCount += 1;
                    }
                  });
                });
              }
            }
          }

          const { data, error: fetchError } = await supabaseBrowserClient
            .from("finished_fabric_rolls")
            .select(
              `
              id,
              qr_code,
              roll_no,
              serial_no,
              length_m,
              grade,
              color,
              coating_type,
              gsm,
              coating_batches:batch_id (
                batch_no
              )
            `
            )
            .in("id", rollIds);

          if (fetchError) throw fetchError;

          const byId = new Map((data || []).map((row: any) => [row.id, row]));

          // Sort items strictly by roll serial_no ASC if printing via issue
          const matchedRows = rollIds.map((id) => byId.get(id)).filter(Boolean);
          matchedRows.sort((a: any, b: any) => (a?.serial_no ?? 0) - (b?.serial_no ?? 0));

          const mapped = matchedRows.map((row: any, index: number) => {
            const batch = Array.isArray(row.coating_batches)
              ? row.coating_batches[0]
              : row.coating_batches;

            return {
              qr_code: row.qr_code || row.roll_no || `FFR-${row.id.slice(0, 8)}`,
              roll_no: row.roll_no || `FFR-${row.id.slice(0, 8)}`,
              serial_no: issueIdParam ? priorActiveRollsCount + index + 1 : (row.serial_no ?? (index + 1)),
              type: "finished_fabric" as const,
              length_m: row.length_m !== null && row.length_m !== undefined ? Number(row.length_m) : null,
              grade: row.grade,
              color: row.color,
              coating_type: row.coating_type,
              gsm: row.gsm,
              batch_no: batch?.batch_no || null,
            };
          });

          setQrData(mapped);
        }
      } catch (err: any) {
        setError(err.message || "Failed to load QR code data.");
      } finally {
        setIsLoading(false);
        hasLoadedRef.current = true;
      }
    }

    fetchQRData();
  }, [rollIdsParam, type, issueIdParam]);

  async function handleDownloadPdf() {
    setPdfError(null);
    setIsGeneratingPdf(true);
    try {
      await generateLabelPdf(qrData, type, {
        issueNo: issueNoParam,
        orderRef: orderRefParam,
      });
    } catch (err: any) {
      setPdfError(err.message || "Failed to generate PDF.");
    } finally {
      setIsGeneratingPdf(false);
    }
  }

  if (isLoading && qrData.length === 0) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-slate-100">
        <p className="text-slate-600">Loading labels...</p>
      </div>
    );
  }

  if (error) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-slate-100">
        <div className="rounded-xl border border-slate-200 bg-white p-8 shadow-sm">
          <p className="mb-4 text-red-600">{error}</p>
          <button
            onClick={() => window.close()}
            className="rounded-lg bg-teal-700 px-4 py-2 text-white hover:bg-teal-800"
          >
            Close
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="label-print-root bg-slate-100 print:bg-white">
      <style jsx global>{`
        @page {
          size: ${LABEL_SIZE_MM}mm ${LABEL_SIZE_MM}mm;
          margin: 0;
        }
        @media print {
          html,
          body {
            margin: 0 !important;
            padding: 0 !important;
            background: white !important;
            -webkit-print-color-adjust: exact;
            print-color-adjust: exact;
          }
          .no-print {
            display: none !important;
          }
          .label-print-root {
            background: white !important;
            padding: 0 !important;
          }
          .qr-label {
            width: ${LABEL_SIZE_MM}mm;
            height: ${LABEL_SIZE_MM}mm;
            page-break-after: always;
            break-after: page;
            page-break-inside: avoid;
            break-inside: avoid;
            box-shadow: none !important;
            border: none !important;
            margin: 0 !important;
            border-radius: 0 !important;
          }
          .qr-label:last-child {
            page-break-after: auto;
            break-after: auto;
          }
        }
      `}</style>

      <div className="no-print mx-auto max-w-xl px-4 py-6">
        <h1 className="text-lg font-semibold text-slate-900">Roll labels ({qrData.length})</h1>
        <p className="mt-2 text-sm text-slate-600">
          100 × 100 mm labels for the Epson TM-C3500 (100 mm × 30 m continuous roll). Download the PDF,
          then print at 100% scale with no margins.
        </p>
        {pdfError && <p className="mt-3 text-sm text-red-600">{pdfError}</p>}
        <div className="mt-4 flex flex-wrap gap-3">
          <button
            onClick={handleDownloadPdf}
            disabled={isGeneratingPdf || qrData.length === 0}
            className="rounded-lg bg-teal-700 px-4 py-2 text-white hover:bg-teal-800 disabled:opacity-60"
          >
            {isGeneratingPdf ? "Building PDF..." : "Download PDF"}
          </button>
          <button
            onClick={() => window.print()}
            className="rounded-lg border border-slate-300 bg-white px-4 py-2 text-slate-700 hover:bg-slate-50"
          >
            Print from browser
          </button>
          <button
            onClick={() => window.close()}
            className="rounded-lg border border-slate-300 bg-white px-4 py-2 text-slate-700 hover:bg-slate-50"
          >
            Close
          </button>
        </div>
      </div>

      <div className="flex flex-col items-center gap-4 p-4 print:gap-0 print:p-0">
        {qrData.map((data) => {
          const isCoating = data.type === "finished_fabric";
          const headerColorClass = isCoating ? getHeaderColorClass(data.gsm) : "bg-slate-700";

          const formattedSerial = data.serial_no != null
            ? String(data.serial_no).padStart(2, "0")
            : "—";

          const internalRollNo = data.roll_no || data.qr_code || "—";

          const tableRows: [string, string][] = isCoating
            ? [
              ["TYPE OF FABRIC", data.coating_type || data.fabric_name || "—"],
              ["COLOUR", data.color || "—"],
              ["GSM", data.gsm != null ? `${Number(data.gsm).toFixed(0)} GSM` : "—"],
              ["BATCH NUMBER", data.batch_no || "—"],
              ["INTERNAL ROLL #", internalRollNo],
              ["ROLL SERIAL #", formattedSerial],
              ["ROLL LENGTH", data.length_m != null ? `${Number(data.length_m).toFixed(2)} MTR` : "—"],
              ["GRADE", data.grade || "A"],
            ]
            : [
              ["TYPE OF FABRIC", data.fabric_name || "BASE FABRIC"],
              ["COLOUR", "NATURAL / GREY"],
              ["GSM", data.gsm != null ? `${Number(data.gsm).toFixed(0)} GSM` : "—"],
              ["BFO NUMBER", data.order_no || "—"],
              ["INTERNAL ROLL #", internalRollNo],
              ["ROLL SERIAL #", formattedSerial],
              ["ROLL LENGTH", data.length_m != null ? `${Number(data.length_m).toFixed(2)} MTR` : "—"],
              ["LOOM NUMBER", data.loom_no != null && data.loom_no !== "" ? `LOOM ${data.loom_no}` : "—"],
            ];

          return (
            <article
              key={data.qr_code}
              className="qr-label relative flex flex-col justify-between overflow-hidden border border-slate-300 bg-white shadow-sm"
              style={{ width: `${LABEL_SIZE_MM}mm`, height: `${LABEL_SIZE_MM}mm` }}
            >
              {/* Header Banner Block */}
              <div
                className={`flex h-[20mm] w-full items-center justify-between px-2 ${headerColorClass}`}
              >
                <div className="flex h-[16mm] w-[58mm] items-center justify-center rounded bg-white p-1">
                  <img src="/Logo.png" alt="Unica" className="max-h-full max-w-full object-contain" />
                </div>
                <div className="flex flex-col items-center justify-center text-white pr-2">
                  <span className="text-xl font-black leading-none">
                    {data.gsm != null ? Number(data.gsm).toFixed(0) : "—"}
                  </span>
                  <span className="text-[10px] font-bold tracking-wider">GSM</span>
                </div>
              </div>

              {/* Data Grid & QR Code Body */}
              <div className="flex h-[67mm] w-full items-center px-2 py-1">
                {/* Grid Table */}
                <div className="w-[58mm] border border-slate-300">
                  {tableRows.map(([label, value], idx) => (
                    <div
                      key={label}
                      className={`flex h-[7.5mm] border-b border-slate-300 last:border-b-0 ${label === "ROLL SERIAL #" ? "bg-emerald-50" : idx % 2 === 0 ? "bg-slate-50" : "bg-white"
                        }`}
                    >
                      <div className="flex w-[24mm] items-center border-r border-slate-300 px-1 text-[6.5px] font-extrabold text-slate-500 uppercase">
                        {label}
                      </div>
                      <div className="flex w-[34mm] items-center truncate px-1.5 text-[8.5px] font-extrabold text-slate-900">
                        {value}
                      </div>
                    </div>
                  ))}
                </div>

                {/* QR Code */}
                <div className="flex w-[38mm] justify-center items-center pl-1">
                  <QRCode
                    value={getRollQrValue(data)}
                    size={115}
                    level="M"
                    includeMargin={false}
                  />
                </div>
              </div>

              {/* Bottom Banner */}
              <div
                className={`flex h-[13mm] w-full flex-col items-center justify-center text-white ${headerColorClass}`}
              >
                <span className="text-xs font-black leading-tight tracking-wider">MADE IN SOUTH AFRICA</span>
                <span className="mt-[1mm] text-[9px] font-medium leading-tight">{COMPANY_ADDRESS}</span>
              </div>
            </article>
          );
        })}
      </div>
    </div>
  );
}