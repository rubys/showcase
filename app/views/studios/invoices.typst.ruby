typst_bundle 'invoice', { summary: invoice_summary, invoices: @invoices.map { |studio, invoice| invoice_data(studio, invoice) },
  description: @event.student_package_description.presence, payment_due: @event.payment_due.presence }
